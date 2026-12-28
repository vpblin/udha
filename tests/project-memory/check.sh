#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
mkdir -p build/memory-tests
swiftc Udha.AIDesktop/Brain/{WorkflowRecovery,Workflow,TokenMeter,TokenPolicy,MemoryReview,RecoveryDraft}.swift -module-cache-path "$PWD/build/memory-tests/cache" Udha.AIDesktop/Brain/ProjectMemory.swift Udha.AIDesktop/Brain/{ProjectLive,Connections,LiveRequests}.swift tests/project-memory/main.swift -o build/memory-tests/check
build/memory-tests/check
python3 tests/project-memory/transport.py
sed 's/struct ProjectFile {/struct FixtureStore {/' Udha.AIDesktop/Brain/ProjectMemory.swift > build/memory-tests/FixtureStore.swift
swiftc Udha.AIDesktop/Brain/{Workflow,TokenPolicy,MemoryReview,RecoveryDraft}.swift -module-cache-path "$PWD/build/memory-tests/cache" build/memory-tests/FixtureStore.swift Udha.AIDesktop/Brain/{ProjectLive,Connections,ProjectBridge}.swift tests/project-memory/Transfer.swift -o build/memory-tests/transfer
build/memory-tests/transfer
swiftc -module-cache-path "$PWD/build/memory-tests/cache" Udha.AIDesktop/Sessions/AttentionAgent.swift tests/project-memory/Permissions.swift -o build/memory-tests/permissions
build/memory-tests/permissions
# Redirect registry, memory and HTTP requests to disposable fixtures.
sed 's@URL.applicationSupportDirectory.appendingPathComponent("Udha.AI/Connections.json")@fixtureDir.appendingPathComponent("Connections.json")@' Udha.AIDesktop/Brain/Connections.swift > build/memory-tests/FixtureConnections.swift
sed -e 's/let file = try ProjectFile(folder)/let file = try ProjectFile(folder, root: fixtureDir)/' -e 's/config.urlCache = nil/config.urlCache = nil; config.protocolClasses = [FixtureProtocol.self]/' Udha.AIDesktop/Brain/ConnectionReader.swift > build/memory-tests/FixtureReader.swift
grep -q 'fixtureDir.appendingPathComponent' build/memory-tests/FixtureConnections.swift
test "$(grep -c 'FixtureProtocol.self' build/memory-tests/FixtureReader.swift)" -eq 2
{ echo 'import Foundation'; sed -n '/^final class InboxNoRedirect:/,/^}/p' Udha.AIDesktop/AskInbox/InboxService.swift; } > build/memory-tests/Redirect.swift
swiftc -module-cache-path "$PWD/build/memory-tests/cache" Udha.AIDesktop/Brain/{Workflow,TokenPolicy,MemoryReview,ProjectMemory,ProjectLive,LiveRequests,RecoveryDraft,SlackChannel}.swift build/memory-tests/{FixtureConnections,FixtureReader}.swift build/memory-tests/Redirect.swift tests/project-memory/LiveTransport.swift -o build/memory-tests/live
build/memory-tests/live
