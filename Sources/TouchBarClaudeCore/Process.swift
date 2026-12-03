import Darwin

public func processIsAlive(_ pid: Int32) -> Bool {
    pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
}

/// The Claude Code process that ran this hook: our parent, skipping any shell in between.
public func claudeProcessID() -> Int32? {
    let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish"]
    var pid = getppid()
    for _ in 0..<3 {
        guard let info = processInfo(pid) else { return nil }
        if !shells.contains(info.name) { return pid }
        pid = info.parent
    }
    return pid > 1 ? pid : nil
}

private func processInfo(_ pid: pid_t) -> (parent: pid_t, name: String)? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
    let name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    return (info.kp_eproc.e_ppid, name)
}
