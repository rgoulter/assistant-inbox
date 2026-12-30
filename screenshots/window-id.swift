#!/usr/bin/swift
// window-id.swift -- print the CoreGraphics window number for an Emacs frame.

import Cocoa
import CoreGraphics

let targetTitle = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Assistant Inbox"
let targetPid: Int? = CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2]) : nil

let opts: CGWindowListOption = [.excludeDesktopElements]
guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else {
    fputs("CGWindowListCopyWindowInfo failed\n", stderr)
    exit(1)
}

// First try title match for the requested PID (if any).
for win in list {
    guard let pid = win[kCGWindowOwnerPID as String] as? Int else { continue }
    if let wanted = targetPid, pid != wanted { continue }
    guard let name = win[kCGWindowName as String] as? String else { continue }
    if name == targetTitle || name.contains(targetTitle) || targetTitle.contains(name) || name.contains("Assistant") {
        if let num = win[kCGWindowNumber as String] as? Int {
            print(num)
            exit(0)
        }
    }
}

// No title match: if we have a PID, accept the largest normal-layer window of that PID.
// This handles windows whose kCGWindowName is nil. Without a PID don't choose arbitrarily.
if let wanted = targetPid {
    var bestNum: Int? = nil
    var bestArea: Int = 0
    for win in list {
        guard let pid = win[kCGWindowOwnerPID as String] as? Int, pid == wanted else { continue }
        guard let layer = win[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
        guard let num = win[kCGWindowNumber as String] as? Int else { continue }
        var area = 0
        if let bounds = win[kCGWindowBounds as String] as? [String: Any] {
            let wVal: Int?
            let hVal: Int?
            if let n = bounds["Width"] as? NSNumber {
                wVal = n.intValue
            } else if let v = bounds["Width"] as? Int {
                wVal = v
            } else if let v = bounds["Width"] as? Double {
                wVal = Int(v)
            } else if let v = bounds["Width"] as? CGFloat {
                wVal = Int(v)
            } else {
                wVal = nil
            }
            if let n = bounds["Height"] as? NSNumber {
                hVal = n.intValue
            } else if let v = bounds["Height"] as? Int {
                hVal = v
            } else if let v = bounds["Height"] as? Double {
                hVal = Int(v)
            } else if let v = bounds["Height"] as? CGFloat {
                hVal = Int(v)
            } else {
                hVal = nil
            }
            if let w = wVal, let h = hVal {
                area = w * h
            }
        }
        // Even windows without bounds info are candidates, but prefer larger.
        if area > bestArea || (bestNum == nil && area == 0) {
            bestArea = area
            bestNum = num
        }
    }
    if let num = bestNum {
        print(num)
        exit(0)
    }
}

let pidInfo = targetPid.map { " pid \($0)" } ?? ""
fputs("no Emacs window found for title \"\(targetTitle)\"\(pidInfo)\n", stderr)
exit(1)
