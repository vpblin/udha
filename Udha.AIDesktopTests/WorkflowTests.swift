import Foundation
import Testing
@testable import Udha_AIDesktop

@MainActor
struct WorkflowTests {
    @Test func profilesPreserveTighterRestrictions() throws {
        for profile in Workflow.Access.allCases {
            for (agent, tool) in [(Workflow.Provider.codex,SessionTool.codex),(.claude,.claude)] {
                let unsafe = tool == .codex ? CodexApprovalMode.bypass.args : ClaudePermissionMode.bypass.args
                let readOnly = Workflow.Access.observer.arguments(for:agent)
                let supervised = Workflow.Access.supervised.arguments(for:agent)
                let limited = try profile.constrained(unsafe,tool:tool)
                #expect(limited == profile.arguments(for:agent))
                #expect(try profile.constrained(readOnly,tool:tool) == readOnly)
                #expect(try profile.constrained(supervised,tool:tool) == (profile == .observer ? readOnly : supervised))
                for flags in [["--sandbox=danger-full-access"],["--permission-mode","bypassPermissions"],
                              ["--settings","invalid"],["-sunsafe"],["--config","approval_policy=never"],
                              ["--dangerously-skip-permissions","--dangerously-skip-permissions"]] {
                    #expect(throws: MemoryFailure.self) { try profile.constrained(flags,tool:tool) }
                }
            }
        }
    }

    @Test func handoffNeverLoosensPermissions() throws {
        func carried(_ args: [String], _ tool: SessionTool) throws -> [String] { try Workflow.carriedPermissions(args, from: tool) }
        #expect(try carried(ClaudePermissionMode.plan.args, .claude) == CodexApprovalMode.readOnly.args)
        #expect(try carried(CodexApprovalMode.readOnly.args, .codex) == ClaudePermissionMode.plan.args)
        #expect(try carried(ClaudePermissionMode.ask.args, .claude) == CodexApprovalMode.ask.args)
        #expect(try carried(ClaudePermissionMode.acceptEdits.args, .claude) == CodexApprovalMode.ask.args)
        #expect(try carried(CodexApprovalMode.workspaceWrite.args + ["resume"], .codex) == ClaudePermissionMode.acceptEdits.args)
        #expect(try carried([], .claude) == CodexApprovalMode.ask.args)
        #expect(try carried(ClaudePermissionMode.bypass.args, .claude) == CodexApprovalMode.workspaceWrite.args)
        #expect(try carried(CodexApprovalMode.bypass.args, .codex) == ClaudePermissionMode.acceptEdits.args)
        #expect(throws: MemoryFailure.self) { try carried(["--disallowedTools", "Edit"], .claude) }
        #expect(throws: MemoryFailure.self) { try carried(["--sandbox", "read-only"], .codex) }
    }

    /// What a reattached session is relaunched with after a login change.
    @Test func aFolderLimitOverridesSavedPermissions() throws {
        for saved in [ClaudePermissionMode.acceptEdits, .bypass] {
            #expect(try Workflow.Access.observer.constrained(saved.args, tool: .claude) == ClaudePermissionMode.plan.args)
            #expect(try Workflow.Access.supervised.constrained(saved.args, tool: .claude) == ClaudePermissionMode.ask.args)
        }
        #expect(throws: MemoryFailure.self) { try Workflow.Access.observer.constrained(["--yolo"], tool: .codex) }
    }

    @Test func projectBriefingShowsMetadataOnly() {
        let updated = ISO8601DateFormatter.string(from:Date(),timeZone:TimeZone(secondsFromGMT:0)!,
                                                  formatOptions:[.withInternetDateTime,.withFractionalSeconds])
        for source in ["Slack","Linear","GitHub"] {
            let identifier = source == "Linear" ? "FIX-7" : "888"
            let page = LivePage(hits:[
                LiveHit(id:identifier,title:"sensitive title",detail:"private detail",updated:updated),
                LiveHit(id:"unexpected text",title:"private",updated:updated)],coverage:"Recent window")
            let report = LiveReport(id:UUID(),source:source,scope:"TEST",retrieved:updated,page:page,failure:nil)
            let result = WorkflowService.summarize(report)
            #expect(!result.failed && result.result.contains("2 in the last 24 hours"))
            #expect(result.result.contains(identifier) == (source != "Slack"))
            #expect(!result.result.contains("private") && !result.result.contains("unexpected") && !result.result.contains("sensitive"))
        }
        let failed = LiveReport(id:UUID(),source:"Slack",scope:"TEST",retrieved:updated,page:nil,failure:"private error")
        let failure = WorkflowService.summarize(failed)
        #expect(failure.failed && !failure.result.contains("private"))
    }

    @Test func separateWorktreeStartsFromCommit() throws {
        let fm = FileManager.default
        let temporary = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? fm.removeItem(at:temporary) }
        let location = temporary.appendingPathComponent("project")
        try fm.createDirectory(at:location,withIntermediateDirectories:true)
        let project = location.resolvingSymlinksInPath().path
        try #require(Git.run(["init","-q"],in:project).status == 0)
        let commit = ["-c","user.name=Udha Test","-c","user.email=fixture@example.invalid",
                      "-c","commit.gpgsign=false","-c","core.hooksPath=/dev/null",
                      "commit","-q","--allow-empty","-m","Synthetic check"]
        try #require(Git.run(commit,in:project).status == 0)
        try Data("private".utf8).write(to:URL(fileURLWithPath:project + "/unstaged"))
        let item = Workflow.Item(reference:"",goal:"Check fixture",acceptance:"Local only",owner:.claude)
        let path = try GitWorktree.create(repoRoot:project,branch:item.isolatedBranch,base:"HEAD",isNewBranch:true).get()
        let reported = try #require(GitWorktree.repoRoot(for:path))
        // Darwin Foundation may shorten /private/var to /var. Check the
        // identity of the directory as well as its branch and commit.
        let expected = try fm.attributesOfItem(atPath:path)
        let actual = try fm.attributesOfItem(atPath:reported)
        #expect(expected[.systemNumber] as? NSNumber == actual[.systemNumber] as? NSNumber)
        #expect(expected[.systemFileNumber] as? NSNumber == actual[.systemFileNumber] as? NSNumber)
        #expect(Git.run(["branch","--show-current"],in:path).trimmedOut == item.isolatedBranch)
        #expect(!fm.fileExists(atPath:path + "/unstaged"))
        #expect(fm.fileExists(atPath:project + "/unstaged"))
        #expect(Git.run(["rev-parse","HEAD"],in:path).trimmedOut == Git.run(["rev-parse","HEAD"],in:project).trimmedOut)
        #expect(Git.run(["rev-parse","--path-format=absolute","--git-common-dir"],in:path).trimmedOut ==
                Git.run(["rev-parse","--path-format=absolute","--git-common-dir"],in:project).trimmedOut)
    }
}
