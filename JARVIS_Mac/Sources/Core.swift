import Foundation
import AppKit
import Speech
import AVFoundation
import Combine

struct Turn: Identifiable, Codable {
    let id = UUID()
    let role: String
    let content: String
    enum CodingKeys: String, CodingKey { case role, content }
}

private final class LocalOnlySessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class Core: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var state = "STANDBY"
    @Published private(set) var detail = "音声システムを起動してください。"
    @Published private(set) var running = false
    @Published private(set) var awake = false
    @Published private(set) var transcript = ""
    @Published private(set) var turns: [Turn] = []
    @Published private(set) var modelReady = false
    @Published private(set) var connection = "未確認"
    @Published var wakeEnabled = true
    @Published var onDeviceOnly = true
    @Published var voiceEnabled = true
    @Published var model = "qwen2.5:3b" {
        didSet {
            if oldValue != model { modelReady = false; connection = "未確認"; history = [] }
        }
    }
    @Published var selectedVoice = ""
    let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("ja") }.sorted { $0.name < $1.name }
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ja-JP"))
    private let engine = AVAudioEngine()
    private let speech = AVSpeechSynthesizer()
    private var voiceRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recTask: SFSpeechRecognitionTask?
    private var tapInstalled = false
    private var generation = UUID()
    private var session = UUID()
    private var utteranceID: ObjectIdentifier?
    private var silence: Task<Void, Never>?
    private var rotation: Task<Void, Never>?
    private var restart: Task<Void, Never>?
    private var replyTask: Task<Void, Never>?
    private var permissionTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var history: [Turn] = []
    private var pending = ""
    private var retries = 0
    private var busy = false
    private var speaking = false
    private let urlSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 150
        config.httpCookieStorage = nil
        return URLSession(configuration: config, delegate: LocalOnlySessionDelegate(), delegateQueue: nil)
    }()
    override init() {
        super.init()
        speech.delegate = self
        append("SYSTEM", "JARVIS / Mac Core 起動完了。会話はアプリ内の一時メモリにのみ保持されます。")
    }
    private func set(_ s: String, _ d: String) { state = s; detail = d }
    private func append(_ r: String, _ t: String) {
        turns.append(Turn(role: r, content: t))
        if turns.count > 100 { turns.removeFirst(turns.count - 100) }
    }
    func clear() { turns = []; history = []; append("SYSTEM", "会話ログを消去しました。") }
    func start() {
        guard !running, permissionTask == nil else { return }
        guard !busy, !speaking else { return }
        set("AUTHORIZING", "マイクと音声認識の許可を確認中…")
        let token = UUID(); session = token
        permissionTask = Task { [weak self] in
            guard let self else { return }
            let mic = await AVCaptureDevice.requestAccess(for: .audio)
            guard !Task.isCancelled, self.session == token else { return }
            guard mic else { self.permissionTask = nil; self.set("ERROR", "マイクが拒否されています。システム設定 → プライバシーとセキュリティ → マイク。"); return }
            let auth = await withCheckedContinuation { (c: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
                SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
            }
            guard !Task.isCancelled, self.session == token else { return }
            self.permissionTask = nil
            guard auth == .authorized else { self.set("ERROR", "音声認識を許可してください。システム設定 → プライバシーとセキュリティ → 音声認識。"); return }
            self.running = true; self.awake = !self.wakeEnabled; self.retries = 0
            self.startListening()
        }
    }
    func stop() {
        session = UUID()
        permissionTask?.cancel(); permissionTask = nil
        replyTask?.cancel(); replyTask = nil
        running = false; awake = false; busy = false
        stopRecognition()
        utteranceID = nil
        speech.stopSpeaking(at: .immediate); speaking = false
        set("STANDBY", "音声システム停止中")
    }
    func changeWakeMode() {
        awake = !wakeEnabled
        if running && !busy && !speaking { set("LISTENING", awake ? "ご指示をどうぞ" : "「ジャービス」と呼びかけてください") }
    }
    func changePrivacy() {
        if running { stop(); start() }
    }
    private func stopRecognition() {
        generation = UUID()
        silence?.cancel(); silence = nil
        rotation?.cancel(); rotation = nil
        restart?.cancel(); restart = nil
        pending = ""; transcript = ""
        if engine.isRunning { engine.stop() }
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        voiceRequest?.endAudio()
        recTask?.cancel(); recTask = nil; voiceRequest = nil
    }
    private func scheduleListen(delay: UInt64 = 420_000_000) {
        restart?.cancel()
        guard running, !busy, !speaking else { return }
        restart = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.startListening()
        }
    }
    private func fail(_ message: String) {
        running = false; awake = false; stopRecognition(); set("ERROR", message)
        append("SYSTEM", message)
    }
    private func startListening() {
        guard running, !busy, !speaking else { return }
        stopRecognition()
        guard let recognizer, recognizer.isAvailable else { fail("日本語の音声認識が利用できません。音声認識の設定と通信状況を確認してください。"); return }
        if onDeviceOnly && !recognizer.supportsOnDeviceRecognition { fail("端末内の日本語音声認識が非対応です。許可する場合のみ「端末内認識のみ」をOFFにして再起動してください。"); return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = onDeviceOnly
        request.contextualStrings = ["ジャービス", "JARVIS", "あるじ", "待機して", "今何時"]
        voiceRequest = request
        let g = generation
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { fail("マイク入力を取得できません。サウンド設定を確認してください。"); return }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
        tapInstalled = true
        engine.prepare()
        do { try engine.start() } catch { fail("マイク開始に失敗：\(error.localizedDescription)"); return }
        set("LISTENING", awake ? "ご指示をどうぞ" : "「ジャービス」と呼びかけてください")
        recTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            let message = error?.localizedDescription
            Task { @MainActor [weak self] in
                self?.handleRecognition(token: g, text: text, final: final, error: message)
            }
        }
        rotation = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            guard !Task.isCancelled, let self, self.generation == g else { return }
            if !self.pending.isEmpty { self.consume(self.pending) }
            else { self.stopRecognition(); self.scheduleListen() }
        }
    }
    private func handleRecognition(token: UUID, text: String?, final: Bool, error: String?) {
        guard token == generation, running, !busy, !speaking else { return }
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            retries = 0; pending = text
            // Do not expose unrelated ambient speech while awaiting the wake phrase.
            if awake || wakePrefix(text) != nil { transcript = text }
            silence?.cancel()
            if final { consume(text); return }
            silence = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_450_000_000)
                guard !Task.isCancelled, let self, self.generation == token else { return }
                self.consume(text)
            }
        }
        if let error {
            let text = pending
            if !text.isEmpty { consume(text); return }
            stopRecognition()
            retries += 1
            if retries >= 4 { fail("音声認識を再開できません：\(error)"); return }
            set("LISTENING", "音声認識を再接続しています…")
            scheduleListen(delay: 900_000_000)
        }
    }
    private func wakePrefix(_ text: String) -> Range<String.Index>? {
        text.range(of: "ジャー?ビス|じゃー?びす|jarvis|ジャーヴィス", options: [.regularExpression, .caseInsensitive])
    }
    private func consume(_ raw: String) {
        stopRecognition()
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let match = wakePrefix(text)
        if wakeEnabled && !awake && match == nil { scheduleListen(); return }
        if match != nil { awake = true }
        let command = (match.map { String(text[$0.upperBound...]) } ?? text).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        if command.isEmpty { if match != nil { answer("お呼びですか、あるじ。") } else { scheduleListen() }; return }
        submit(command)
    }
    func submit(_ input: String) {
        let q = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy, !speaking else { return }
        stopRecognition()
        append("YOU", q)
        if let a = local(q) { answer(a); return }
        guard modelReady else {
            answer("自由な会話にはMacのローカルAIが必要です。設定のAI接続テストをお試しください。")
            return
        }
        busy = true; set("THINKING", "ローカルAIで処理中…")
        let token = session
        let prior = history
        let selectedModel = model
        replyTask = Task { [weak self] in
            guard let self else { return }
            do {
                let a = try await self.chat(q, model: selectedModel, prior: prior)
                guard !Task.isCancelled, self.session == token else { return }
                guard self.model == selectedModel else { self.busy = false; self.answer("モデルが変更されました。もう一度ご指示ください。"); return }
                self.history = Array((prior + [Turn(role: "user", content: q), Turn(role: "assistant", content: a)]).suffix(12))
                self.busy = false; self.replyTask = nil; self.answer(a)
            } catch {
                guard !Task.isCancelled, self.session == token else { return }
                self.busy = false; self.replyTask = nil; self.modelReady = false; self.connection = "接続エラー"
                self.answer("ローカルAIの応答に失敗しました。Ollamaを確認してください。")
                self.append("SYSTEM", error.localizedDescription)
            }
        }
    }
    private func local(_ q: String) -> String? {
        if q.range(of: "^(待機して|待機|スリープ)(ください)?$", options: .regularExpression) != nil { wakeEnabled = true; awake = false; return "呼びかけ待機に戻ります。" }
        if q.range(of: "^(音声停止|マイク停止|停止して)(ください)?$", options: .regularExpression) != nil { stop(); return "マイクを停止しました。" }
        if q.range(of: "^(ジャー?ビス|jarvis)$", options: [.regularExpression,.caseInsensitive]) != nil { awake = true; return "お呼びですか、あるじ。" }
        if q.range(of: "^(今)?(何時|時刻)(ですか|教えて)?[？?]?$", options: .regularExpression) != nil { return "現在時刻は\(Date().formatted(date: .omitted, time: .shortened))です。" }
        if q.range(of: "^(今日(は)?(何日|何曜日)|日付)(ですか|教えて)?[？?]?$", options: .regularExpression) != nil { return "本日は\(Date().formatted(date: .complete, time: .omitted))です。" }
        if q.range(of: "^(名前は|名前|あなたは誰|自己紹介)(ですか|してください|して)?[？?]?$", options: .regularExpression) != nil { return "私はあるじ専属のAIアシスタント、JARVISです。" }
        if q.range(of: "^(こんにちは|こんばんは|おはよう|おはようございます)[。！!]?$", options: .regularExpression) != nil { return "ご機嫌はいかがですか、あるじ。" }
        if q.range(of: "^(ありがとう|ありがとうございます)[。！!]?$", options: .regularExpression) != nil { return "お役に立てて何よりです。" }
        if q.range(of: "タイマー.*(解除|停止|キャンセル)", options: .regularExpression) != nil { timerTask?.cancel(); timerTask = nil; return "タイマーを解除しました。" }
        let parts = q.replacingOccurrences(of: " ", with: "")
        if let regex = try? NSRegularExpression(pattern: "^([0-9]+)(秒|分|時間)(間|の)?(タイマー|後に知らせて)$"), let m = regex.firstMatch(in: parts, range: NSRange(parts.startIndex..., in: parts)),
           let rn = Range(m.range(at: 1), in: parts), let ru = Range(m.range(at: 2), in: parts), let n = Int(parts[rn]), n > 0 && n <= 86400 {
            let unit = String(parts[ru]); let multiplier = ["秒":1,"分":60,"時間":3600][unit] ?? 1
            let seconds = n * multiplier
            guard seconds <= 86400 else { return "24時間以内で指定してください。" }
            timerTask?.cancel()
            timerTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds)*1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                self.timerTask = nil
                if self.busy || self.speaking { self.append("JARVIS", "あるじ、タイマーが終了しました。") }
                else { self.answer("あるじ、タイマーが終了しました。") }
            }
            return "\(n)\(unit)のタイマーを開始しました。アプリを起動したままにしてください。"
        }
        if q == "システム診断" { return "システムは稼働中です。ローカルAIは\(modelReady ? "接続済み" : "未接続")です。" }
        return nil
    }
    func voiceTest() {
        guard !busy, !speaking else { return }
        answer("JARVISです。音声システムのテストを開始します。", forceVoice: true)
    }
    private func answer(_ text: String, forceVoice: Bool = false) {
        append("JARVIS", text)
        guard voiceEnabled || forceVoice else { set(running ? "LISTENING" : "STANDBY", running ? "ご指示をどうぞ" : "テキストモード"); scheduleListen(); return }
        stopRecognition()
        speaking = true; set("SPEAKING", "応答中")
        let u = AVSpeechUtterance(string: text)
        u.voice = voices.first(where: { $0.identifier == selectedVoice }) ?? AVSpeechSynthesisVoice(language: "ja-JP")
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 0.92
        u.pitchMultiplier = 0.84
        utteranceID = ObjectIdentifier(u)
        speech.speak(u)
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in self?.speechEnded(id) }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in self?.speechEnded(id) }
    }
    private func speechEnded(_ id: ObjectIdentifier) {
        guard utteranceID == id else { return }
        utteranceID = nil; speaking = false
        set(running ? "LISTENING" : "STANDBY", running ? (awake ? "ご指示をどうぞ" : "「ジャービス」と呼びかけてください") : "音声システム停止中")
        scheduleListen()
    }
    func checkAI() {
        let selected = model
        // Only explicit local tags are permitted. No Ollama cloud models.
        guard ["qwen2.5:1.5b","qwen2.5:3b","qwen2.5:7b"].contains(selected) else { modelReady = false; connection = "モデル未対応"; return }
        connection = "接続確認中…"
        Task {
            do {
                var req = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/tags")!)
                req.timeoutInterval = 5
                let (data, response) = try await urlSession.data(for: req)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                struct ModelInfo: Decodable { let name: String }
                struct Tags: Decodable { let models: [ModelInfo] }
                let names = try JSONDecoder().decode(Tags.self, from: data).models.map(\.name)
                guard model == selected else { return }
                modelReady = names.contains(selected)
                connection = modelReady ? "接続済み / Mac内" : "モデル未取得"
                append("SYSTEM", modelReady ? "ローカルAI接続成功：\(selected)" : "Ollamaは稼働中。\(selected) を取得してください。")
            } catch {
                guard model == selected else { return }
                modelReady = false; connection = "Ollama未接続"
                append("SYSTEM", "Ollamaを起動してから接続テストを実行してください。")
            }
        }
    }
    private func chat(_ q: String, model: String, prior: [Turn]) async throws -> String {
        struct Payload: Encodable {
            let model: String; let messages: [Turn]; let stream = false
            let options = ["num_ctx": 4096, "num_predict": 300]
        }
        struct Reply: Decodable { let message: Turn }
        let prompt = "あなたはJARVISという日本語のAI秘書。ユーザーをあるじと呼ぶ。簡潔な敬語で、落ち着きと控えめなユーモアを持って話す。分からないことを捏造しない。実行できない操作はできたと言わない。外部情報や個人情報へのアクセスはない。回答は読み上げしやすい日本語で。"
        let safeHistory = prior.suffix(12)
        let messages = [Turn(role: "system", content: prompt)] + Array(safeHistory) + [Turn(role: "user", content: String(q.prefix(4000)))]
        var req = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/chat")!)
        req.httpMethod = "POST"; req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(Payload(model: model, messages: Array(messages)))
        let (data, response) = try await urlSession.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let text = try JSONDecoder().decode(Reply.self, from: data).message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw URLError(.cannotDecodeContentData) }
        return text
    }
}
