import Foundation

/// What a program wants to know of a machine before its first command there (technical-design.md
/// §14.9): one read-only script, one line for the program.
public enum HostFacts {
    static let tools = ["python3", "uv", "conda", "git", "gcc", "cmake", "java", "node", "docker", "tmux", "rsync", "rg"]

    /// Prints `key=value` lines. For sh and bash, on Linux and macOS; asks nothing that leaves a
    /// trace in the server's logs (no sudo).
    public static let script = #"""
    if [ "$(uname -s)" = Darwin ]; then
      echo "os=macOS $(sw_vers -productVersion)"; echo "cpus=$(sysctl -n hw.ncpu)"; echo "mem=$(($(sysctl -n hw.memsize) / 1024))"
    else
      o=$(. /etc/os-release 2>/dev/null; echo "$PRETTY_NAME")
      case "$(uname -s)" in MINGW*|MSYS*) o=$(uname -s); o="Windows (build ${o##*-}), commands run in Git's bash" ;; esac
      echo "os=${o:-$(uname -sr)}"
      grep -qi microsoft /proc/version 2>/dev/null && echo wsl=1
      echo "cpus=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN)"
      awk '/^MemTotal:/ {print "mem=" $2} /^MemAvailable:/ {print "memfree=" $2}' /proc/meminfo
      l=$(cat /sys/fs/cgroup/memory.max /sys/fs/cgroup/memory/memory.limit_in_bytes 2>/dev/null | head -n 1)
      case "$l" in ""|*[!0-9]*) ;; *) echo "memlimit=$l" ;; esac
    fi
    echo "arch=$(uname -m)"; echo "user=$(id -un)"; echo "home=$HOME"
    df -Pk "$HOME" 2>/dev/null | awk 'NR == 2 {print "disk=" $2 " " $4}'
    n=$(command -v nvidia-smi) || for p in /usr/lib/wsl/lib/nvidia-smi /usr/bin/nvidia-smi; do [ -x $p ] && n=$p && echo "nvidia=$p" && break; done
    if [ -n "$n" ]; then
      t=; command -v timeout >/dev/null 2>&1 && t="timeout 3"
      $t "$n" --query-gpu=name,memory.total,memory.used --format=csv,noheader,nounits 2>/dev/null | sed 's/^/gpu=/'
    fi
    for t in \#(tools.joined(separator: " ")); do if command -v $t >/dev/null 2>&1; then echo "has=$t"; else echo "no=$t"; fi; done
    command -v conda >/dev/null 2>&1 || for d in "$HOME/miniconda3" "$HOME/anaconda3" "$HOME/miniforge3" "$HOME/mambaforge" /opt/conda /opt/miniconda3 /opt/anaconda3; do [ -x "$d/bin/conda" ] && echo "conda=$d/bin/conda" && break; done
    :
    """#

    /// The script's output as one line; nil when it says nothing useful.
    public static func line(host: String, _ output: String) -> String? {
        var one: [String: String] = [:], many: [String: [String]] = [:]
        for l in output.split(separator: "\n") {
            guard let eq = l.firstIndex(of: "=") else { continue }
            let k = String(l[..<eq]), v = l[l.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard !v.isEmpty else { continue }
            if one[k] == nil { one[k] = v }
            many[k, default: []].append(v)
        }
        guard let os = one["os"] else { return nil }
        var parts = [os + (one["wsl"] != nil ? " in WSL" : "") + (one["arch"].map { ", \($0)" } ?? "")]
        if let c = one["cpus"] { parts.append("\(c) CPUs") }
        if let total = one["mem"].flatMap(Double.init) {
            if let limit = one["memlimit"].flatMap(Double.init), limit / 1024 < total {
                parts.append("\(size(limit / 1024)) memory (a container's limit)")
            } else {
                parts.append("\(size(total)) memory" + (one["memfree"].flatMap(Double.init).map { ", \(size($0)) free" } ?? ""))
            }
        }
        var gpus: [(String, Int)] = []
        for g in many["gpu"] ?? [] {
            let f = g.components(separatedBy: ", ")
            guard f.count == 3, let total = Double(f[1]), let used = Double(f[2]) else { continue }
            let s = "\(f[0]) \(size(total * 1024)), \(size(used * 1024)) used"
            if let i = gpus.firstIndex(where: { $0.0 == s }) { gpus[i].1 += 1 } else { gpus.append((s, 1)) }
        }
        if !gpus.isEmpty { parts.append("GPU " + gpus.map { ($0.1 > 1 ? "\($0.1)× " : "") + $0.0 }.joined(separator: " and ")) }
        if let d = one["disk"]?.split(separator: " ").compactMap({ Double($0) }), d.count == 2 {
            parts.append("\(size(d[1])) of \(size(d[0])) free in \(one["home"] ?? "~")")
        }
        if let u = one["user"] { parts.append("user \(u)") }
        var s = "(Your first command on \(host). The machine: " + parts.joined(separator: "; ") + "."
        if let has = many["has"] { s += " On the PATH: " + has.joined(separator: " ") + "." }
        if let no = many["no"] { s += " Not there: " + no.joined(separator: " ") + "." }
        for k in ["conda", "nvidia"] { if let p = one[k] { s += " \((p as NSString).lastPathComponent) is \(p)." } }
        return s + ")"
    }

    /// KiB, as people say it.
    static func size(_ kib: Double) -> String {
        let g = kib / 1_048_576
        return g >= 1000 ? String(format: "%.1f TB", g / 1024) : g >= 10 ? String(format: "%.0f GB", g) : g >= 1 ? String(format: "%.1f GB", g) : String(format: "%.0f MB", kib / 1024)
    }
}
