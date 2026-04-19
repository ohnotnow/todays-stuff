import Foundation
import EventKit

// MARK: - CLI flags

let noTTS = CommandLine.arguments.contains("--no-tts")

// MARK: - Fetch today's reminders via EventKit

struct Item {
    let title: String
    let due: Date?
}

let store = EKEventStore()
var fetched: [Item] = []
var fetchError: String?

let outerSemaphore = DispatchSemaphore(value: 0)

store.requestFullAccessToReminders { granted, error in
    defer { outerSemaphore.signal() }

    if let error {
        fetchError = "Permission error: \(error.localizedDescription)"
        return
    }
    guard granted else {
        fetchError = "Access to Reminders was not granted."
        return
    }

    let cal = Calendar.current
    let startOfToday = cal.startOfDay(for: Date())
    let startOfTomorrow = cal.date(byAdding: .day, value: 1, to: startOfToday)!

    let predicate = store.predicateForIncompleteReminders(
        withDueDateStarting: startOfToday,
        ending: startOfTomorrow,
        calendars: nil
    )

    let innerSemaphore = DispatchSemaphore(value: 0)
    store.fetchReminders(matching: predicate) { reminders in
        let sorted = (reminders ?? []).sorted {
            let lhs = $0.dueDateComponents?.date ?? .distantFuture
            let rhs = $1.dueDateComponents?.date ?? .distantFuture
            return lhs < rhs
        }
        fetched = sorted.map { r in
            Item(
                title: r.title.isEmpty ? "(untitled)" : r.title,
                due: r.dueDateComponents?.date
            )
        }
        innerSemaphore.signal()
    }
    _ = innerSemaphore.wait(timeout: .now() + 10)
}

_ = outerSemaphore.wait(timeout: .now() + 15)

if let err = fetchError {
    FileHandle.standardError.write(Data("\(err)\n".utf8))
    exit(1)
}

// MARK: - Print ASCII table

func formatTime(_ date: Date?) -> String {
    guard let date else { return "—" }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_GB")
    f.dateFormat = "HH:mm"
    return f.string(from: date)
}

let timeHeader = "time"
let titleHeader = "reminder"

let rows: [(String, String)] = fetched.map { (formatTime($0.due), $0.title) }

if rows.isEmpty {
    print("Nothing on the cards today.")
} else {
    let timeWidth = max(timeHeader.count, rows.map { $0.0.count }.max() ?? 0)
    let titleWidth = max(titleHeader.count, rows.map { $0.1.count }.max() ?? 0)

    func pad(_ s: String, _ width: Int) -> String {
        let shortfall = width - s.count
        return shortfall > 0 ? s + String(repeating: " ", count: shortfall) : s
    }

    func row(_ a: String, _ b: String) -> String {
        "| \(pad(a, timeWidth)) | \(pad(b, titleWidth)) |"
    }

    let sep = "+" + String(repeating: "-", count: timeWidth + 2)
            + "+" + String(repeating: "-", count: titleWidth + 2) + "+"

    print(sep)
    print(row(timeHeader, titleHeader))
    print(sep)
    for (t, title) in rows {
        print(row(t, title))
    }
    print(sep)
}

// MARK: - Decide whether to do voice readout

let envKey = ProcessInfo.processInfo.environment["MISTRAL_API_KEY"]

let skipReason: String? = {
    if noTTS { return "--no-tts flag set" }
    if envKey == nil { return "MISTRAL_API_KEY not set" }
    return nil
}()

if let reason = skipReason {
    print("Skipping voice readout — \(reason).")
    exit(0)
}

let apiKey = envKey!

// MARK: - Mistral API calls

print("Asking Jane for a briefing…")

struct ChatMessage: Codable { let role: String; let content: String }
struct ChatRequest: Codable {
    let model: String
    let messages: [ChatMessage]
    let max_tokens: Int
    let temperature: Double
}
struct ChatResponse: Codable {
    struct Choice: Codable { struct Msg: Codable { let content: String }; let message: Msg }
    let choices: [Choice]
}

struct TTSRequest: Codable {
    let input: String
    let model: String
    let response_format: String
    let voice_id: String
}
struct TTSResponse: Codable { let audio_data: String }

enum APIError: Error { case http(Int, String); case noBody; case decode(String) }

func postJSON<T: Decodable>(
    url: String,
    body: Data,
    apiKey: String,
    timeout: TimeInterval,
    as: T.Type
) throws -> T {
    var req = URLRequest(url: URL(string: url)!)
    req.httpMethod = "POST"
    req.addValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    req.addValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = body
    req.timeoutInterval = timeout

    let sem = DispatchSemaphore(value: 0)
    var data: Data?
    var response: URLResponse?
    var err: Error?
    URLSession.shared.dataTask(with: req) { d, r, e in
        data = d; response = r; err = e
        sem.signal()
    }.resume()
    _ = sem.wait(timeout: .now() + timeout + 5)

    if let err { throw err }
    guard let data else { throw APIError.noBody }
    if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
        let body = String(data: data, encoding: .utf8) ?? "<binary>"
        throw APIError.http(http.statusCode, body)
    }
    do {
        return try JSONDecoder().decode(T.self, from: data)
    } catch {
        let preview = String(data: data.prefix(200), encoding: .utf8) ?? "<binary>"
        throw APIError.decode("\(error) — body: \(preview)")
    }
}

let summaryPrompt = """
You are giving the user a short spoken morning briefing of today's reminders. British English.
Warm but brisk — like a colleague giving a heads-up over coffee. One or two short sentences, under 40 words total.
Mention the most important items with their times where helpful. If there are many, group or highlight rather than reading every one.
If the list is empty, give a short cheerful all-clear — vary the phrasing, e.g. "Nothing on the cards today — enjoy the quiet." No preamble.
No markdown, no emoji, no preamble like "here's a summary".
"""

let listForLLM = fetched.isEmpty
    ? "(no reminders scheduled for today)"
    : fetched.map { "- \(formatTime($0.due)): \($0.title)" }.joined(separator: "\n")

do {
    let chatBody = try JSONEncoder().encode(ChatRequest(
        model: "mistral-small-latest",
        messages: [
            ChatMessage(role: "system", content: summaryPrompt),
            ChatMessage(role: "user", content: listForLLM),
        ],
        max_tokens: 200,
        temperature: 0.4
    ))
    let chat = try postJSON(
        url: "https://api.mistral.ai/v1/chat/completions",
        body: chatBody,
        apiKey: apiKey,
        timeout: 30,
        as: ChatResponse.self
    )
    let summary = (chat.choices.first?.message.content ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)

    guard !summary.isEmpty else {
        print("Voice readout skipped — LLM returned an empty summary.")
        exit(0)
    }

    print("\n\(summary)\n")

    let ttsBody = try JSONEncoder().encode(TTSRequest(
        input: summary,
        model: "voxtral-mini-tts-2603",
        response_format: "mp3",
        voice_id: "gb_jane_neutral"
    ))
    let tts = try postJSON(
        url: "https://api.mistral.ai/v1/audio/speech",
        body: ttsBody,
        apiKey: apiKey,
        timeout: 60,
        as: TTSResponse.self
    )
    guard let audio = Data(base64Encoded: tts.audio_data) else {
        print("Voice readout skipped — TTS response had no decodable audio.")
        exit(0)
    }

    let stamp = Int(Date().timeIntervalSince1970)
    let tmp = URL(fileURLWithPath: "/tmp/today-\(stamp).mp3")
    try audio.write(to: tmp)

    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
    p.arguments = [tmp.path]
    p.standardOutput = Pipe()
    p.standardError = Pipe()
    try p.run()
    p.waitUntilExit()
} catch {
    let msg: String
    switch error {
    case APIError.http(let code, let body):
        msg = "Mistral returned HTTP \(code) — \(body.prefix(200))"
    case APIError.decode(let detail):
        msg = "Couldn't decode Mistral response — \(detail.prefix(200))"
    case APIError.noBody:
        msg = "No response body from Mistral."
    default:
        msg = "\(error.localizedDescription)"
    }
    print("Voice readout failed: \(msg)")
    exit(0)
}
