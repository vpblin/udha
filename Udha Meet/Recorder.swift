import AppKit
import AVFoundation
import os
enum Log {
    nonisolated static let meeting = Logger(subsystem: "local.udha.meet.recorder", category: "audio")
    nonisolated static let voice = meeting
}

struct Pulse: Codable {
    var id: String
    var start, time: Double
    var mic: Bool
    var title: String
    func valid(_ now: Double) -> Bool {
        id.count == 32 && id.allSatisfy { $0.isHexDigit } &&
        now >= time - 1 && now - time < 12 && start <= time
    }
    func allowMic(_ now: Double) -> Bool { mic && valid(now) && now-time < 2.5 }
}
struct Caption: Codable {
    let start,end:Double
    let name,text:String
}
struct Ack: Codable {let state:String;let time:Double}
func readJSON<T: Decodable>(_ url:URL) -> T? {
    guard let data=try? Data(contentsOf:url) else {return nil}
    return try? JSONDecoder().decode(T.self,from:data)
}
func save<T: Encodable>(_ value:T,_ url:URL) throws {
    let encoder=JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(value).write(to:url,options:.atomic)
}
let fm=FileManager.default
let support=fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
let root=support.appendingPathComponent("Udha Meet")
let library=support.appendingPathComponent("Udha.AI/Meetings")
var now:Double { Date().timeIntervalSince1970 }

// If the local AAC codec cannot open, preserve PCM as a playable WAV.
final class Track {
    let encoder: MeetingAudioWriter?
    var raw:FileHandle?
    var bytes:UInt32=0
    init(url:URL) throws {
        encoder=MeetingAudioWriter(url:url)
        if encoder==nil {
            let path=url.deletingPathExtension().appendingPathExtension("wav")
            try Data(count:44).write(to:path,options:.withoutOverwriting)
            raw=try FileHandle(forWritingTo:path)
            try raw?.seekToEnd()
        }
    }
    func append(_ pcm:Data) {
        if let encoder {encoder.append(pcm);return}
        guard let raw,Int(bytes)+pcm.count<Int(UInt32.max)-44 else{return}
        do {try raw.write(contentsOf:pcm);bytes+=UInt32(pcm.count)}
        catch {Log.meeting.error("PCM write failed")}
    }
    func close() throws {
        encoder?.close()
        guard let raw else{return}
        var header=Data("RIFF".utf8)
        func put<T:FixedWidthInteger>(_ x:T){withUnsafeBytes(of:x.littleEndian){header.append(contentsOf:$0)}}
        put(bytes+36);header.append(Data("WAVEfmt ".utf8))
        put(UInt32(16));put(UInt16(1));put(UInt16(1));put(UInt32(16000));put(UInt32(32000))
        put(UInt16(2));put(UInt16(16));header.append(Data("data".utf8));put(bytes)
        try raw.seek(toOffset:0);try raw.write(contentsOf:header);try raw.close()
    }
}
final class Archive {
    let id:String, work:URL, audio:URL, pulse:Pulse
    var mic:Track?, system:Track?
    var heard=false,local=false
    init(_ p:Pulse, in parent:URL) throws {
        pulse=p; id=p.id
        work=parent.appendingPathComponent(id)
        audio=work.appendingPathComponent("audio")
        guard !fm.fileExists(atPath:audio.path) else { throw CocoaError(.fileWriteFileExists) }
        try fm.createDirectory(at:audio,withIntermediateDirectories:true)
        try save(p,work.appendingPathComponent("call.json"))
        mic=try Track(url:audio.appendingPathComponent("mic.m4a"))
        system=try Track(url:audio.appendingPathComponent("system.m4a"))
    }
    func append(_ data:Data, microphone:Bool, enabled:Bool=true) {
        let signal=enabled && data.withUnsafeBytes { buf in buf.bindMemory(to:Int16.self).contains { $0.magnitude > 32 } }
        if microphone {
            local = local || signal
            mic?.append(enabled ? data : Data(count:data.count))
        } else {
            heard = heard || signal
            system?.append(data)
        }
    }
    func finish(at end:Double,to library:URL) throws -> URL {
        try mic?.close();try system?.close();mic=nil;system=nil
        let rows:[String:Caption] = readJSON(work.appendingPathComponent("captions.json")) ?? [:]
        let segments=rows.values.map { c in
            let mine=c.name.lowercased()=="you"
            return TranscriptSegment(source:mine ? .mic:.system,speaker:mine ? "Me":c.name,text:c.text,
                startTime:max(0,c.start/1000-pulse.start),endTime:max(0,c.end/1000-pulse.start))
        }.sorted{$0.startTime<$1.startTime}
        let name="meet-"+id
        let dir=work.appendingPathComponent("export")
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        let streams=["mic","system"].filter { track in
            let valid=["m4a","wav"].contains { ext in
                let file=audio.appendingPathComponent(track+"."+ext)
                guard let attrs=try? fm.attributesOfItem(atPath:file.path), let size=attrs[.size] as? NSNumber else{return false}
                return size.intValue>128
            }
            guard valid else{return false}
            return track=="mic" ? local : heard
        }
        var meeting=Meeting(title:pulse.title, createdAt:Date(timeIntervalSince1970:pulse.start),
                            endedAt:Date(timeIntervalSince1970:end),hasAudio:!streams.isEmpty,folderName:name)
        if streams.isEmpty {meeting.summary="No audible audio detected. Check Udha Meet recording permissions."}
        if segments.isEmpty {meeting.summary += " No captions received. Check Meet captions."}
        try save(meeting,dir.appendingPathComponent("meeting.json"))
        TranscriptJSONLWriter.rewrite(segments,meetingFolder:dir)
        guard TranscriptJSONLWriter.load(meetingFolder:dir).count==segments.count else {throw CocoaError(.fileWriteUnknown)}
        let readable=["# "+pulse.title,meeting.summary]+segments.map{"[\(Int($0.startTime)/60):\(String(format:"%02d",Int($0.startTime)%60))] **\($0.speaker)**  \($0.text)"}
        try readable.joined(separator:"\n\n").write(to:dir.appendingPathComponent("transcript-named.md"),atomically:true,encoding:.utf8)
        try fm.moveItem(at:audio,to:dir.appendingPathComponent("audio"))
        try fm.createDirectory(at:library,withIntermediateDirectories:true)
        let target=library.appendingPathComponent(name)
        try fm.moveItem(at:dir,to:target)
        try? fm.removeItem(at:work.appendingPathComponent("captions.json"))
        try? fm.removeItem(at:work.appendingPathComponent("call.json"))
        return target
    }
}

@MainActor final class Controller:NSObject,NSApplicationDelegate {
    let tap=SystemAudioTap(),mic=AudioCapture()
    var archive:Archive?, latest:Pulse?
    var item:NSStatusItem!
    var busy=false, ackTime=0.0
    var timer:Timer?
    func applicationDidFinishLaunching(_ notification:Notification) {
        item=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        item.button?.title="Meet"
        let menu=NSMenu()
        for (label,action) in [("Stop this recording",#selector(stop)),("Open Udha meetings",#selector(show)),("Check audio permissions",#selector(permissions))] {
            let i=menu.addItem(withTitle:label,action:action,keyEquivalent:"")
            i.target=self
        }
        item.menu=menu
        timer=Timer.scheduledTimer(withTimeInterval:0.4,repeats:true){[weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
        if CommandLine.arguments.contains("--setup"){ permissions() }
    }
    @objc func show(){ NSWorkspace.shared.open(library) }
    @objc func permissions(){
        Task {
            let ok=await SystemAudioAccess().requestAccess()
            let granted=await AudioCapture.requestPermission()
            let a=NSAlert()
            a.messageText="Udha Meet"
            a.informativeText="Chrome audio permission: \(ok ? "allowed":"check System Settings")\nMicrophone permission: \(granted ? "allowed":"check System Settings")\n\nReload Udha Meet in Chrome. Join a Meet call with captions enabled. The Meet menu lets you stop recording."
            NSApp.activate(ignoringOtherApps:true)
            a.runModal()
        }
    }
    func active() -> Pulse? {
        guard let p:Pulse=readJSON(root.appendingPathComponent("active.json")),p.valid(now),
              !fm.fileExists(atPath:root.appendingPathComponent(p.id+"/ended.json").path) else{return nil}
        return p
    }
    func status(_ text:String) {
        guard let a=archive else{return}
        try? save(Ack(state:text,time:now),a.work.appendingPathComponent("status.json"))
        ackTime=now
    }
    @objc func stop(){
        guard let a=archive else{return}
        try? save(["at":now],a.work.appendingPathComponent("ended.json"))
        latest=nil
        if !busy {finish()}
    }
    func finish(){
        guard let a=archive else{return}
        archive=nil;latest=nil
        try? save(["at":now],a.work.appendingPathComponent("ended.json"))
        mic.stop();tap.stop()
        tap.onAudioChunk=nil;mic.onAudioChunk=nil
        do {
            let folder = try a.finish(at:now,to:library)
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("ai.udha.meet.saved"), object: folder.lastPathComponent,
                userInfo:nil, deliverImmediately:true)
            item.button?.title=(a.heard || a.local) ? "Meet ✓":"Meet ⚠"
        } catch { item.button?.title="Meet save error";Log.meeting.error("Export failed: \(error.localizedDescription)") }
    }
    func tick() async {
        guard !busy else{return}
        let p=active()
        latest=p
        if let a=archive,a.id != p?.id {finish();return}
        guard let p else{return}
        if archive==nil {
            busy=true
            defer {busy=false}
            do {archive=try Archive(p,in:root)} catch {item.button?.title="Meet storage error";return}
            item.button?.title="🔴 Meet"
            status("starting audio")
            tap.onAudioChunk={ [weak self] data in
                guard let self,let a=self.archive,a.id==p.id,self.latest?.valid(now)==true else{return}
                a.append(data,microphone:false)
            }
            mic.onAudioChunk={ [weak self] data in
                guard let self,let a=self.archive,a.id==p.id else{return}
                a.append(data,microphone:true,enabled:self.latest?.allowMic(now)==true)
            }
            if await SystemAudioAccess().requestAccess(),active()?.id==p.id {try? await tap.start()}
            if active()?.id==p.id && AVCaptureDevice.authorizationStatus(for:.audio) == .authorized {try? await mic.start()}
            latest=active()
            if latest?.id != p.id {finish();return}
        }
        if now-ackTime>1,let a=archive {
            let remote=a.heard ? "Chrome audio detected":"no Chrome audio yet"
            status(remote+(p.mic ? (a.local ? " · mic audio detected":" · check mic"):" · mic excluded"))
        }
    }
    func applicationWillTerminate(_ notification:Notification){stop()}
}

@main struct Recorder {
    static let controller=Controller()
    static func main() throws {
        umask(0o077)
        if CommandLine.arguments.count==3 && CommandLine.arguments[1]=="--fixture" {
            let base=URL(fileURLWithPath:CommandLine.arguments[2])
            guard let p:Pulse=readJSON(base.appendingPathComponent("active.json")),p.valid(p.time),!p.valid(p.time+13),!p.allowMic(p.time+3) else {throw CocoaError(.fileReadCorruptFile)}
            let archive=try Archive(p,in:base)
            let tone=(0..<32000).map { Int16(7000*sin(Double($0)*0.17)) }.withUnsafeBytes{Data($0)}
            archive.append(tone,microphone:false)
            archive.append(tone,microphone:true,enabled:false)
            precondition(!archive.local)
            archive.append(tone,microphone:true)
            let out=try archive.finish(at:p.time+5,to:base.appendingPathComponent("library"))
            let decoder=JSONDecoder();decoder.dateDecodingStrategy = .iso8601
            let decoded=try decoder.decode(Meeting.self,from:Data(contentsOf:out.appendingPathComponent("meeting.json")))
            precondition(decoded.hasAudio && decoded.endedAt != nil && TranscriptJSONLWriter.load(meetingFolder:out).count==2)
            print("Synthetic audio and Udha import passed")
            return
        }
        let app=NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate=controller
        app.run()
    }
}
