import AppKit
import Charts
import CommonCrypto
import Foundation
import Security
import SwiftUI
import WebKit

private let portalOrigin = URL(string: "https://webportal.jiit.ac.in:6011")!
private let portalAPI = "https://webportal.jiit.ac.in:6011/StudentPortalAPI"

struct PortalSession: Codable {
    let token: String
    let username: String
    let instituteId: String
    let clientId: String
    let memberId: String
    let enrollmentNo: String
    let name: String

    init(response: [String: Any]) throws {
        let body = (response["response"] as? [String: Any]) ?? response
        guard let token = body["token"] as? String, !token.isEmpty,
              let instituteId = body["value"] as? String, !instituteId.isEmpty else {
            throw PortalError.message("JIIT login response was missing a session token.")
        }
        self.token = token
        self.username = body["Username"] as? String ?? ""
        self.instituteId = instituteId
        self.clientId = body["clientid"] as? String ?? ""
        self.memberId = body["memberid"] as? String ?? ""
        self.enrollmentNo = body["enrollmentno"] as? String ?? ""
        self.name = body["name"] as? String ?? body["Username"] as? String ?? "JIIT Student"
    }
}

struct Semester: Identifiable, Hashable {
    let id: String
    let code: String
    let description: String
    var label: String { description.isEmpty ? code : description }
}

struct AttendanceSubject: Identifiable {
    let id: String
    let title: String
    let code: String
    let percent: Double?
    let components: [AttendanceComponent]
}

struct AttendanceComponent: Identifiable {
    let id: String
    let label: String
    let title: String
    let percent: Double?
}

struct AttendanceClass: Identifiable {
    let id: String
    let datetime: String
    let present: String
    let takenBy: String
    let classType: String
    let status: String

    var isPresent: Bool { present.caseInsensitiveCompare("Present") == .orderedSame }
    var isExtra: Bool { classType.caseInsensitiveCompare("Extra") == .orderedSame }
    var date: Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Kolkata")
        formatter.dateFormat = "dd/MM/yyyy"
        return formatter.date(from: String(datetime.prefix(10)))
    }
    var time: String {
        guard let open = datetime.firstIndex(of: "("), let close = datetime.lastIndex(of: ")"), open < close else { return "" }
        return String(datetime[datetime.index(after: open)..<close])
            .replacingOccurrences(of: ":AM", with: " AM", options: .caseInsensitive)
            .replacingOccurrences(of: ":PM", with: " PM", options: .caseInsensitive)
    }
}

struct AttendanceTrendPoint: Identifiable {
    let index: Int
    let percent: Double
    var id: Int { index }
}

struct ExamPaper: Identifiable {
    let id = UUID()
    let date: String
    let subject: String
    let code: String
    let time: String
    let room: String
    let seat: String
}

enum PortalError: LocalizedError, Equatable {
    case message(String)
    case sessionExpired
    case badResponse

    var errorDescription: String? {
        switch self {
        case .message(let message): return message
        case .sessionExpired: return "Your JIIT session expired. Sign in again with Google."
        case .badResponse: return "JIIT returned a response this app could not read."
        }
    }
}

enum SessionVault {
    private static let service = "in.codelif.jportal.mac"
    private static let account = "portal-session"

    static func load() -> PortalSession? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(PortalSession.self, from: data)
    }

    static func save(_ session: PortalSession) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }

    static func clear() {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ] as CFDictionary)
    }
}

struct JIITAPI {
    let session: PortalSession

    func attendanceMeta() async throws -> (headers: [[String: Any]], semesters: [Semester]) {
        let value = try await post("/StudentClassAttendance/getstudentInforegistrationforattendence", [
            "instituteid": session.instituteId
        ])
        let object = value as? [String: Any] ?? [:]
        let headers = object["headerlist"] as? [[String: Any]] ?? []
        let semesters = (object["semlist"] as? [[String: Any]] ?? []).compactMap(Semester.init(json:))
        guard !headers.isEmpty, !semesters.isEmpty else {
            let keys = object.keys.sorted().joined(separator: ", ")
            throw PortalError.message("JIIT returned attendance metadata without a semester list (fields: \(keys.isEmpty ? "none" : keys)). Sign out and sign in again if this keeps happening.")
        }
        return (headers, semesters)
    }

    func attendance(_ semester: Semester, semesterNumber: String) async throws -> [AttendanceSubject] {
        let value = try await post("/StudentClassAttendance/getstudentattendancedetail", [
            "instituteid": session.instituteId,
            "registrationcode": semester.code,
            "registrationid": semester.id,
            "stynumber": semesterNumber
        ])
        let object = value as? [String: Any] ?? [:]
        let rows = object["studentattendancelist"] as? [[String: Any]] ?? []
        return rows.compactMap { row in
            guard let id = row["subjectid"] as? String else { return nil }
            let code = row["individualsubjectcode"] as? String ?? ""
            let rawTitle = row["subjectcode"] as? String ?? code
            let title = rawTitle.replacingOccurrences(of: "(\(code))", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            let components: [AttendanceComponent] = [
                ("L", "Lecture", "Lsubjectcomponentid", "Lpercentage"),
                ("T", "Tutorial", "Tsubjectcomponentid", "Tpercentage"),
                ("P", "Practical", "Psubjectcomponentid", "Ppercentage")
            ].compactMap { label, componentTitle, key, percentKey in
                guard let componentId = row[key] as? String, !componentId.isEmpty else { return nil }
                return AttendanceComponent(id: componentId, label: label, title: componentTitle, percent: number(row[percentKey]))
            }
            let hasLectures = components.contains { $0.label == "L" || $0.label == "T" }
            let percent = number(row[hasLectures ? "LTpercantage" : "Ppercentage"])
                ?? number(row["Lpercentage"])
            return AttendanceSubject(id: id, title: title.isEmpty ? code : title, code: code, percent: percent, components: components)
        }
    }

    func dailyAttendance(_ semester: Semester, subject: AttendanceSubject) async throws -> [AttendanceClass] {
        let value = try await post("/StudentClassAttendance/getstudentsubjectpersentage", [
            "instituteid": session.instituteId,
            "subjectid": subject.id,
            "registrationid": semester.id,
            "cmpidkey": subject.components.map { ["subjectcomponentid": $0.id] },
            "subjectcode": subject.code,
            "registrationcode": semester.code
        ])
        let object = value as? [String: Any] ?? [:]
        let rows = object["studentAttdsummarylist"] as? [[String: Any]] ?? []
        return rows.enumerated().map { index, row in
            let datetime = row["datetime"] as? String ?? ""
            let present = row["present"] as? String ?? ""
            let teacher = row["attendanceby"] as? String ?? ""
            let type = row["classtype"] as? String ?? ""
            let status = row["attendancestatus"] as? String ?? ""
            return AttendanceClass(
                id: "\(datetime)|\(present)|\(teacher)|\(index)",
                datetime: datetime,
                present: present,
                takenBy: teacher,
                classType: type,
                status: status
            )
        }
    }

    func examSemesters() async throws -> [Semester] {
        let value = try await post("/studentcommonsontroller/getsemestercode-withstudentexamevents", [
            "clientid": session.clientId,
            "instituteid": session.instituteId
        ])
        let object = value as? [String: Any] ?? [:]
        let inner = object["semesterCodeinfo"] as? [String: Any] ?? [:]
        return (inner["semestercode"] as? [[String: Any]] ?? []).compactMap(Semester.init(json:))
    }

    func examPapers(_ semester: Semester) async throws -> [ExamPaper] {
        let eventsValue = try await post("/studentcommonsontroller/getstudentexamevents", [
            "instituteid": session.instituteId,
            "registationid": semester.id
        ])
        let eventRoot = eventsValue as? [String: Any] ?? [:]
        let eventGroup = eventRoot["eventcode"] as? [String: Any] ?? [:]
        let events = eventGroup["examevent"] as? [[String: Any]] ?? []
        var papers: [ExamPaper] = []
        for event in events {
            guard let eventId = event["exameventid"] as? String else { continue }
            let eventSemesterId = event["registrationid"] as? String ?? semester.id
            let scheduleValue = try await post("/studentsttattview/getstudent-examschedule", [
                "instituteid": session.instituteId,
                "exameventid": eventId,
                "registrationid": eventSemesterId
            ])
            let rows = (scheduleValue as? [String: Any])?["subjectinfo"] as? [[String: Any]] ?? []
            papers.append(contentsOf: rows.map { row in
                ExamPaper(
                    date: row["datetime"] as? String ?? "",
                    subject: row["subjectdesc"] as? String ?? "Exam",
                    code: row["subjectcode"] as? String ?? "",
                    time: [row["datetimefrom"] as? String, row["datetimeupto"] as? String].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " – "),
                    room: row["roomcode"] as? String ?? "",
                    seat: row["seatno"] as? String ?? ""
                )
            })
        }
        return papers.sorted {
            guard let lhs = parsePortalDate($0.date), let rhs = parsePortalDate($1.date) else { return $0.date < $1.date }
            return lhs == rhs ? $0.time < $1.time : lhs < rhs
        }
    }

    private func post(_ path: String, _ payload: [String: Any]) async throws -> Any {
        guard let url = URL(string: portalAPI + path) else { throw PortalError.badResponse }
        var attempt = 0
        while true {
            let sentAt = PortalClock.now()
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 45
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
            request.setValue("Bearer \(session.token)", forHTTPHeaderField: "Authorization")
            request.setValue(localName(at: sentAt), forHTTPHeaderField: "LocalName")
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw PortalError.badResponse }
            PortalClock.observe(http.value(forHTTPHeaderField: "Date"))
            if http.statusCode == 401 { throw PortalError.sessionExpired }
            if http.statusCode == 403 { throw PortalError.message("JIIT rejected this request (403).") }
            if data.isEmpty, attempt == 0, PortalClock.dateSequence(sentAt) != PortalClock.dateSequence(PortalClock.now()) {
                attempt += 1
                continue
            }
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw PortalError.message("JIIT returned an empty or unreadable response (HTTP \(http.statusCode)).")
            }
            guard let status = root["status"] as? [String: Any] else {
                throw PortalError.message("JIIT response had no status envelope (HTTP \(http.statusCode)).")
            }
            let state = status["responseStatus"] as? String ?? "unknown"
            guard state == "Success" else {
                let errors = (status["errors"] as? [String] ?? []).joined(separator: ", ")
                throw PortalError.message("JIIT rejected the request (\(state), HTTP \(http.statusCode))\(errors.isEmpty ? "" : ": \(errors)")")
            }
            guard let value = root["response"], !(value is NSNull) else {
                throw PortalError.message("JIIT returned success but no data.")
            }
            return value
        }
    }

    private func localName(at now: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata") ?? .current
        let day = calendar.component(.day, from: now)
        let month = calendar.component(.month, from: now)
        let year = calendar.component(.year, from: now) % 100
        let weekday = calendar.component(.weekday, from: now) - 1
        let dd = String(format: "%02d", day)
        let mm = String(format: "%02d", month)
        let yy = String(format: "%02d", year)
        let seq = "\(dd.first!)\(mm.first!)\(yy.first!)\(weekday)\(dd.last!)\(mm.last!)\(yy.last!)"
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        let noise = String((0..<9).compactMap { _ in alphabet.randomElement() })
        let plain = String(noise.prefix(4)) + seq + String(noise.suffix(5))
        return aesBase64(plain, key: "qa8y\(seq)ty1pn", iv: "dcek9wb8frty1pnm") ?? ""
    }

    private func aesBase64(_ text: String, key: String, iv: String) -> String? {
        let input = Data(text.utf8)
        let keyData = Data(key.utf8)
        let ivData = Data(iv.utf8)
        var output = Data(count: input.count + kCCBlockSizeAES128)
        var moved = 0
        let status = output.withUnsafeMutableBytes { outputBuffer in
            input.withUnsafeBytes { inputBuffer in
                keyData.withUnsafeBytes { keyBuffer in
                    ivData.withUnsafeBytes { ivBuffer in
                        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                keyBuffer.baseAddress, kCCKeySizeAES128, ivBuffer.baseAddress,
                                inputBuffer.baseAddress, input.count, outputBuffer.baseAddress,
                                outputBuffer.count, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        output.count = moved
        return output.base64EncodedString()
    }
}

private enum PortalClock {
    private static let lock = NSLock()
    private static var offset: TimeInterval = 0

    static func now() -> Date {
        lock.lock()
        let currentOffset = offset
        lock.unlock()
        return Date().addingTimeInterval(currentOffset)
    }

    static func observe(_ header: String?) {
        guard let header else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        guard let serverDate = formatter.date(from: header) else { return }
        lock.lock()
        offset = serverDate.timeIntervalSinceNow
        lock.unlock()
    }

    static func dateSequence(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata") ?? .current
        let day = String(format: "%02d", calendar.component(.day, from: date))
        let month = String(format: "%02d", calendar.component(.month, from: date))
        let year = String(format: "%02d", calendar.component(.year, from: date) % 100)
        let weekday = calendar.component(.weekday, from: date) - 1
        return "\(day.first!)\(month.first!)\(year.first!)\(weekday)\(day.last!)\(month.last!)\(year.last!)"
    }
}

extension Semester {
    init?(json: [String: Any]) {
        guard let id = json["registrationid"] as? String,
            let code = json["registrationcode"] as? String else { return nil }
        self.id = id
        self.code = code
        self.description = json["registrationdesc"] as? String ?? ""
    }
}

private func number(_ value: Any?) -> Double? {
    if let n = value as? NSNumber { return n.doubleValue }
    if let s = value as? String { return Double(s) }
    return nil
}

private func parsePortalDate(_ value: String) -> Date? {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "Asia/Kolkata")
    formatter.dateFormat = "dd/MM/yyyy"
    return formatter.date(from: value.trimmingCharacters(in: .whitespacesAndNewlines))
}

@MainActor
final class AppModel: ObservableObject {
    @Published var session: PortalSession?
    @Published var isLoading = false
    @Published var error: String?
    @Published var selectedPage = "Attendance"
    @Published var semesters: [Semester] = []
    @Published var selectedSemester: Semester?
    @Published var attendance: [AttendanceSubject] = []
    @Published var dailyClasses: [AttendanceClass] = []
    @Published var dailyLoading = false
    @Published var loadedDailySubjectId: String?
    @Published var selectedAttendanceSubject: AttendanceSubject?
    @Published var detailSelectedDate: Date?
    @Published var detailVisibleMonth = Date()
    @Published var examSemesters: [Semester] = []
    @Published var selectedExamSemester: Semester?
    @Published var examPapers: [ExamPaper] = []
    @Published var studentHeader = ""

    init() {
        session = SessionVault.load()
        if session != nil { Task { await refresh() } }
    }

    func receiveLogin(_ body: String) {
        do {
            guard let data = body.data(using: .utf8),
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw PortalError.badResponse
            }
            let newSession = try PortalSession(response: object)
            session = newSession
            SessionVault.save(newSession)
            error = nil
            Task { await refresh() }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func signOut() {
        session = nil
        semesters = []
        attendance = []
        dailyClasses = []
        loadedDailySubjectId = nil
        selectedAttendanceSubject = nil
        detailSelectedDate = nil
        examPapers = []
        SessionVault.clear()
    }

    func refresh() async {
        guard let session else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let api = JIITAPI(session: session)
            let meta = try await api.attendanceMeta()
            semesters = meta.semesters
            let h = meta.headers.first
            studentHeader = [h?["name"] as? String, h?["programdesc"] as? String, h?["branchdesc"] as? String]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            if selectedSemester == nil || !meta.semesters.contains(selectedSemester!) {
                selectedSemester = meta.semesters.first
                dailyClasses = []
                loadedDailySubjectId = nil
            }
            if let selectedSemester {
                attendance = try await api.attendance(selectedSemester, semesterNumber: h?["stynumber"] as? String ?? "")
            }
            examSemesters = try await api.examSemesters()
            if selectedExamSemester == nil || !examSemesters.contains(selectedExamSemester!) {
                selectedExamSemester = examSemesters.first
            }
            if let selectedExamSemester {
                examPapers = try await api.examPapers(selectedExamSemester)
            }
            error = nil
        } catch {
            if error is PortalError && (error as? PortalError) == .sessionExpired {
                signOut()
            }
            self.error = error.localizedDescription
        }
    }

    func changeSemester(_ semester: Semester) async {
        selectedSemester = semester
        dailyClasses = []
        loadedDailySubjectId = nil
        selectedAttendanceSubject = nil
        detailSelectedDate = nil
        guard let session else { return }
        do {
            let meta = try await JIITAPI(session: session).attendanceMeta()
            attendance = try await JIITAPI(session: session).attendance(semester, semesterNumber: meta.headers.first?["stynumber"] as? String ?? "")
        } catch let err { self.error = err.localizedDescription }
    }

    func changeExamSemester(_ semester: Semester) async {
        selectedExamSemester = semester
        guard let session else { return }
        do { examPapers = try await JIITAPI(session: session).examPapers(semester) }
        catch let err { self.error = err.localizedDescription }
    }

    func loadDailyAttendance(for subject: AttendanceSubject) async {
        guard let session, let selectedSemester else {
            error = "Choose a semester before opening class history."
            return
        }
        if loadedDailySubjectId == subject.id { return }
        loadedDailySubjectId = subject.id
        dailyClasses = []
        dailyLoading = true
        defer { dailyLoading = false }
        do {
            dailyClasses = try await JIITAPI(session: session).dailyAttendance(selectedSemester, subject: subject)
        } catch let err {
            loadedDailySubjectId = nil
            error = err.localizedDescription
        }
    }
}

@main
struct JPortalMacApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .frame(minWidth: 850, minHeight: 600)
        }
        .windowStyle(.titleBar)
    }
}

struct RootView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Group {
            if model.session == nil {
                LoginScreen(model: model)
            } else {
                PortalWindow(model: model)
            }
        }
        .alert("JPortal", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK", role: .cancel) { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
    }
}

struct LoginScreen: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "graduationcap.fill").font(.system(size: 27)).foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 3) {
                    Text("JPortal").font(.title2.weight(.semibold))
                    Text("Sign in with your JIIT Google account").foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(22)
            Divider()
            PortalLoginWebView { model.receiveLogin($0) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Image(systemName: "lock.shield")
                Text("Sign-in happens on JIIT's portal. Your session is stored in macOS Keychain.")
                Spacer()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(12)
        }
    }
}

struct PortalLoginWebView: NSViewRepresentable {
    let onLogin: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onLogin: onLogin) }
    func makeNSView(context: Context) -> WKWebView {
        let controller = WKUserContentController()
        controller.add(context.coordinator, name: "jportal")
        controller.addUserScript(WKUserScript(source: Self.loginHook, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.load(URLRequest(url: portalOrigin.appendingPathComponent("studentportal/")))
        context.coordinator.mainWebView = web
        return web
    }
    func updateNSView(_ nsView: WKWebView, context: Context) {}

    private static let loginHook = #"""
    (() => {
      if (window.__jportalMacHook) return;
      window.__jportalMacHook = true;
      const endpoint = "generate-token-google-signin";
      const notify = body => {
        try { window.webkit.messageHandlers.jportal.postMessage(body); } catch (_) {}
      };
      const originalOpen = XMLHttpRequest.prototype.open;
      const originalSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function(method, url) {
        this.__jportalURL = String(url);
        return originalOpen.apply(this, arguments);
      };
      XMLHttpRequest.prototype.send = function() {
        if (this.__jportalURL && this.__jportalURL.includes(endpoint)) {
          this.addEventListener("load", () => notify(this.responseText));
        }
        return originalSend.apply(this, arguments);
      };
      const originalFetch = window.fetch;
      if (originalFetch) window.fetch = function(input) {
        const url = String(input && input.url || input);
        const result = originalFetch.apply(this, arguments);
        if (url.includes(endpoint)) result.then(response => response.clone().text().then(notify));
        return result;
      };
    })();
    """#

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        private let onLogin: (String) -> Void
        weak var mainWebView: WKWebView?
        private var popupWindow: NSWindow?
        init(onLogin: @escaping (String) -> Void) { self.onLogin = onLogin }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? String else { return }
            DispatchQueue.main.async { self.onLogin(body) }
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard navigationAction.targetFrame == nil else { return nil }
            let popup = WKWebView(frame: NSRect(x: 0, y: 0, width: 560, height: 700), configuration: configuration)
            popup.customUserAgent = mainWebView?.customUserAgent
            popup.uiDelegate = self
            let panel = NSPanel(contentRect: popup.frame, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            panel.title = "Sign in with Google"
            panel.contentView = popup
            panel.center()
            panel.makeKeyAndOrderFront(nil)
            popupWindow = panel
            return popup
        }

        func webViewDidClose(_ webView: WKWebView) {
            popupWindow?.close()
            popupWindow = nil
        }
    }
}

struct PortalWindow: View {
    @ObservedObject var model: AppModel
    var body: some View {
        NavigationSplitView {
            List(selection: $model.selectedPage) {
                Label("Attendance", systemImage: "chart.donut")
                    .tag("Attendance")
                Label("Exams", systemImage: "calendar")
                    .tag("Exams")
            }
            .listStyle(.sidebar)
            .navigationTitle("JPortal")
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.session?.name ?? "Student").font(.headline).lineLimit(1)
                    Text(model.session?.enrollmentNo ?? "").font(.caption).foregroundStyle(.secondary)
                    Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right") { model.signOut() }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .padding(.top, 3)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } detail: {
            Group {
                if model.selectedPage == "Exams" { ExamPage(model: model) }
                else { AttendancePage(model: model) }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let message = model.error {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(message).font(.callout).textSelection(.enabled)
                        Spacer(minLength: 8)
                        Button("Dismiss") { model.error = nil }.buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.12))
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await model.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                        .help("Refresh portal data")
                }
            }
        }
        .overlay {
            if model.isLoading { ProgressView("Loading from JIIT…").padding(18).background(.regularMaterial).clipShape(RoundedRectangle(cornerRadius: 12)) }
        }
    }
}

struct AttendancePage: View {
    @ObservedObject var model: AppModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Attendance").font(.largeTitle.bold())
                    Text(model.studentHeader.isEmpty ? "Your current semester" : model.studentHeader).foregroundStyle(.secondary)
                }
                if !model.semesters.isEmpty {
                    Picker("Semester", selection: Binding(get: { model.selectedSemester }, set: { value in if let value { Task { await model.changeSemester(value) } } })) {
                        ForEach(model.semesters) { semester in Text(semester.label).tag(Optional(semester)) }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: 360, alignment: .leading)
                }
                if model.attendance.isEmpty && !model.isLoading {
                    ContentUnavailableView("No attendance data", systemImage: "chart.bar.xaxis", description: Text("Try refreshing after the portal updates your attendance."))
                        .frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14)], spacing: 14) {
                        ForEach(model.attendance) { subject in
                            Button {
                                model.selectedAttendanceSubject = subject
                                model.detailSelectedDate = nil
                                Task { await model.loadDailyAttendance(for: subject) }
                            } label: {
                                AttendanceCard(subject: subject)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Show daily attendance for \(subject.title)")
                        }
                    }
                }
            }
            .padding(28)
        }
        .sheet(item: $model.selectedAttendanceSubject) { subject in
            AttendanceDetailSheet(
                model: model,
                subject: subject,
                classes: model.loadedDailySubjectId == subject.id ? model.dailyClasses : [],
                isLoading: model.dailyLoading,
                onRefresh: { Task { await model.loadDailyAttendance(for: subject) } }
            )
            .frame(minWidth: 720, minHeight: 760)
        }
    }
}

struct AttendanceCard: View {
    let subject: AttendanceSubject
    var body: some View {
        HStack(spacing: 16) {
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 8)
                Circle().trim(from: 0, to: min(max((subject.percent ?? 0) / 100, 0), 1))
                    .stroke((subject.percent ?? 0) >= 75 ? Color.green : Color.orange, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(subject.percent.map { "\(Int($0.rounded()))%" } ?? "—")
                    .font(.system(.headline, design: .rounded).bold())
                    .minimumScaleFactor(0.7)
            }
            .frame(width: 62, height: 62)
            VStack(alignment: .leading, spacing: 5) {
                Text(subject.title).font(.headline).lineLimit(2)
                Text(subject.code).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.quaternary, lineWidth: 1))
    }
}

struct AttendanceDetailSheet: View {
    @ObservedObject var model: AppModel
    let subject: AttendanceSubject
    let classes: [AttendanceClass]
    let isLoading: Bool
    let onRefresh: () -> Void

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.firstWeekday = 2
        value.timeZone = TimeZone(identifier: "Asia/Kolkata") ?? .current
        return value
    }

    private var regularCount: Int { classes.filter { !$0.isExtra }.count }
    private var attendedCount: Int { classes.filter(\.isPresent).count }
    private var extraCount: Int { classes.filter(\.isExtra).count }
    private var groupedClasses: [String: [AttendanceClass]] {
        Dictionary(grouping: classes.filter { $0.date != nil }) { dateKey($0.date!) }
    }
    private var datesInMonth: [Int] {
        guard let range = calendar.range(of: .day, in: .month, for: model.detailVisibleMonth) else { return [] }
        return Array(range)
    }
    private var leadingEmptyDays: Int {
        guard let first = datesInMonth.first, let date = calendar.date(bySetting: .day, value: first, of: model.detailVisibleMonth) else { return 0 }
        return (calendar.component(.weekday, from: date) - calendar.firstWeekday + 7) % 7
    }
    private var trend: [AttendanceTrendPoint] {
        let ordered = classes.filter { $0.date != nil }.sorted {
            if dateKey($0.date!) != dateKey($1.date!) { return $0.date! < $1.date! }
            return $0.datetime < $1.datetime
        }
        var present = 0
        var total = 0
        var result: [AttendanceTrendPoint] = []
        for record in ordered {
            if record.isPresent { present += 1 }
            if !record.isExtra { total += 1 }
            if total > 0 { result.append(AttendanceTrendPoint(index: result.count + 1, percent: Double(present) * 100 / Double(total))) }
        }
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(subject.title).font(.title2.bold())
                    Text(subject.code).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise", action: onRefresh)
                Button("Done", systemImage: "xmark", action: { model.selectedAttendanceSubject = nil }).labelStyle(.iconOnly)
                    .help("Close attendance details")
            }
            .padding(22)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if isLoading {
                        ProgressView("Loading every class…")
                            .frame(maxWidth: .infinity, minHeight: 160)
                    } else if classes.isEmpty {
                        ContentUnavailableView("No class history", systemImage: "calendar", description: Text("The portal has no daily attendance records for this subject yet."))
                            .frame(maxWidth: .infinity, minHeight: 220)
                    } else {
                        summary
                        if !subject.components.isEmpty { components }
                        calendarSection
                        selectedDaySection
                        if trend.count > 1 { trendSection }
                        allClassesSection
                    }
                }
                .padding(22)
            }
        }
        .onAppear {
            if let latest = classes.compactMap(\.date).max() {
                model.detailSelectedDate = model.detailSelectedDate ?? latest
                model.detailVisibleMonth = calendar.dateInterval(of: .month, for: latest)?.start ?? latest
            }
        }
        .onChange(of: classes.count) { _, _ in
            if let latest = classes.compactMap(\.date).max(), model.detailSelectedDate == nil {
                model.detailSelectedDate = latest
                model.detailVisibleMonth = calendar.dateInterval(of: .month, for: latest)?.start ?? latest
            }
        }
    }

    private var summary: some View {
        HStack(spacing: 18) {
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 10)
                Circle().trim(from: 0, to: min(max((subject.percent ?? 0) / 100, 0), 1))
                    .stroke((subject.percent ?? 0) >= 75 ? Color.green : Color.orange, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(subject.percent.map { "\(Int($0.rounded()))%" } ?? "—")
                    .font(.system(.title3, design: .rounded).bold())
            }
            .frame(width: 82, height: 82)
            VStack(alignment: .leading, spacing: 5) {
                Text("\(attendedCount) attended · \(regularCount) regular classes").font(.headline)
                Text(extraCount == 0 ? "Every class recorded by the portal" : "Includes \(extraCount) extra \(extraCount == 1 ? "class" : "classes")")
                    .font(.subheadline).foregroundStyle(.secondary)
                if regularCount > 0 { Text(attendanceAdvice).font(.subheadline.weight(.medium)).foregroundStyle((subject.percent ?? 0) < 75 ? .orange : .green) }
            }
            Spacer()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 16))
    }

    private var attendanceAdvice: String {
        let target = 75.0
        let percentage = subject.percent ?? 0
        if percentage < target {
            let needed = Int(ceil((target * Double(regularCount) - 100 * Double(attendedCount)) / (100 - target)))
            return "Attend the next \(max(0, needed)) \(needed == 1 ? "class" : "classes") to reach 75%."
        }
        let canMiss = Int(floor((100 * Double(attendedCount) - target * Double(regularCount)) / target))
        return canMiss > 0 ? "You can miss \(canMiss) more \(canMiss == 1 ? "class" : "classes") and stay at 75%." : "At the 75% line; try not to miss the next class."
    }

    private var components: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Components").font(.title3.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 10)], spacing: 10) {
                ForEach(subject.components) { component in
                    HStack(spacing: 12) {
                        Text(component.label).font(.headline).frame(width: 34, height: 34).background(.blue.opacity(0.12), in: Circle())
                        Text(component.title).font(.subheadline)
                        Spacer()
                        Text(component.percent.map { "\(Int($0.rounded()))%" } ?? "—").font(.headline)
                    }
                    .padding(12)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            Text("Component percentages come from the portal and may update once a day.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var calendarSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Calendar").font(.title3.bold())
                Spacer()
                Button { shiftMonth(-1) } label: { Image(systemName: "chevron.left") }.buttonStyle(.plain)
                Text(monthTitle(model.detailVisibleMonth)).font(.headline).frame(minWidth: 130)
                Button { shiftMonth(1) } label: { Image(systemName: "chevron.right") }.buttonStyle(.plain)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 6) {
                ForEach(["M", "T", "W", "T", "F", "S", "S"].indices, id: \.self) { index in
                    Text(["M", "T", "W", "T", "F", "S", "S"][index])
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
                ForEach(0..<leadingEmptyDays, id: \.self) { _ in Color.clear.frame(height: 42) }
                ForEach(datesInMonth, id: \.self) { day in
                    calendarDay(day)
                }
            }
            HStack(spacing: 14) {
                legend("Present", color: .green)
                legend("Absent", color: .red)
                legend("Mixed", color: .orange)
            }
            .font(.caption)
        }
        .padding(16)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))
    }

    private func calendarDay(_ day: Int) -> some View {
        let date = calendar.date(bySetting: .day, value: day, of: model.detailVisibleMonth) ?? model.detailVisibleMonth
        let records = groupedClasses[dateKey(date)] ?? []
        let tint: Color? = records.isEmpty ? nil : (records.allSatisfy(\.isPresent) ? .green : (records.allSatisfy { !$0.isPresent } ? .red : .orange))
        let isSelected = model.detailSelectedDate.map { calendar.isDate($0, inSameDayAs: date) } ?? false
        return Button { model.detailSelectedDate = date } label: {
            VStack(spacing: 4) {
                Text("\(day)").font(.subheadline.monospacedDigit())
                Circle().fill(tint ?? .clear).frame(width: 6, height: 6)
            }
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(isSelected ? Color.accentColor.opacity(0.17) : .clear, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(isSelected ? Color.accentColor : .clear, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(records.isEmpty ? dateTitle(date) : "\(dateTitle(date)): \(records.count) \(records.count == 1 ? "class" : "classes")")
    }

    private var selectedDaySection: some View {
        let rows = model.detailSelectedDate.map { groupedClasses[dateKey($0)] ?? [] } ?? []
        return VStack(alignment: .leading, spacing: 8) {
            Text(model.detailSelectedDate.map { dateTitle($0) } ?? "Choose a day")
                .font(.title3.bold())
            if let selectedDate = model.detailSelectedDate, rows.isEmpty {
                Text(selectedDate > Date() ? "Nothing marked yet for this day." : "No class was recorded on this day.")
                    .foregroundStyle(.secondary).padding(.vertical, 8)
            } else {
                ForEach(rows) { record in AttendanceClassRow(record: record) }
            }
        }
    }

    private var trendSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Attendance trend").font(.title3.bold())
            Chart(trend) { point in
                LineMark(x: .value("Class", point.index), y: .value("Attendance", point.percent))
                    .foregroundStyle(Color.accentColor)
                    .interpolationMethod(.catmullRom)
                RuleMark(y: .value("Target", 75)).foregroundStyle(.secondary.opacity(0.5)).lineStyle(StrokeStyle(dash: [5, 4]))
            }
            .chartYScale(domain: 0...100)
            .chartYAxis { AxisMarks(position: .leading) { value in AxisValueLabel { if let v = value.as(Int.self) { Text("\(v)%") } } } }
            .frame(height: 170)
        }
    }

    private var allClassesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Every class").font(.title3.bold())
            ForEach(classes.sorted { lhs, rhs in
                if let left = lhs.date, let right = rhs.date, !calendar.isDate(left, inSameDayAs: right) { return left > right }
                return lhs.datetime > rhs.datetime
            }) { record in AttendanceClassRow(record: record) }
        }
    }

    private func legend(_ title: String, color: Color) -> some View {
        Label(title, systemImage: "circle.fill").labelStyle(.titleAndIcon).foregroundStyle(color)
    }

    private func shiftMonth(_ amount: Int) {
        guard let next = calendar.date(byAdding: .month, value: amount, to: model.detailVisibleMonth),
              let start = calendar.dateInterval(of: .month, for: next)?.start else { return }
        model.detailVisibleMonth = start
    }

    private func dateKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private func dateTitle(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEE, d MMM yyyy"
        return formatter.string(from: date)
    }

    private func monthTitle(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "MMMM yyyy"
        return formatter.string(from: date)
    }
}

struct AttendanceClassRow: View {
    let record: AttendanceClass
    private var statusColor: Color { record.isPresent ? .green : .red }
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: record.isPresent ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.title3).foregroundStyle(statusColor)
            VStack(alignment: .leading, spacing: 4) {
                Text(record.date.map { dateText($0) } ?? record.datetime).font(.subheadline.weight(.medium))
                HStack(spacing: 7) {
                    if !record.time.isEmpty { Text(record.time) }
                    if !record.classType.isEmpty && record.classType != "Regular" { Text(record.classType) }
                    if !record.takenBy.isEmpty { Text(record.takenBy) }
                    if !record.status.isEmpty && record.status.caseInsensitiveCompare(record.present) != .orderedSame { Text(record.status) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(record.isPresent ? "Present" : "Absent").font(.caption.weight(.semibold)).foregroundStyle(statusColor)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 11))
    }

    private func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Kolkata")
        formatter.dateFormat = "EEE, d MMM yyyy"
        return formatter.string(from: date)
    }
}

struct ExamPage: View {
    @ObservedObject var model: AppModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Exams").font(.largeTitle.bold())
                    Text("Upcoming exam schedule").foregroundStyle(.secondary)
                }
                if !model.examSemesters.isEmpty {
                    Picker("Semester", selection: Binding(get: { model.selectedExamSemester }, set: { value in if let value { Task { await model.changeExamSemester(value) } } })) {
                        ForEach(model.examSemesters) { semester in Text(semester.label).tag(Optional(semester)) }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: 360, alignment: .leading)
                }
                if model.examPapers.isEmpty && !model.isLoading {
                    ContentUnavailableView("No exam schedule", systemImage: "calendar.badge.clock", description: Text("The portal has not posted an exam schedule for this semester."))
                        .frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(model.examPapers) { paper in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(paper.date).font(.headline)
                                    Spacer()
                                    Text(paper.time).font(.subheadline).foregroundStyle(.secondary)
                                }
                                Text(paper.subject).font(.title3.weight(.semibold))
                                HStack(spacing: 14) {
                                    if !paper.code.isEmpty { Label("Code: \(paper.code)", systemImage: "book.closed") }
                                    Label(paper.room.isEmpty ? "Room pending" : "Room: \(paper.room)", systemImage: "mappin.and.ellipse")
                                    Label(paper.seat.isEmpty ? "Seat pending" : "Seat: \(paper.seat)", systemImage: "chair.lounge")
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.background, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.quaternary, lineWidth: 1))
                        }
                    }
                }
            }
            .padding(28)
        }
    }
}
