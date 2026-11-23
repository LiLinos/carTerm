import Testing
@testable import SSHControl

@Suite struct SSHConfigTests {
    func lister(_ files: [String: String], globs: [String: [String]] = [:]) -> SSHConfigHostLister {
        SSHConfigHostLister(home: "/h", readFile: { files[$0] }, glob: { globs[$0] ?? [] })
    }

    @Test func parsesHostsSkippingWildcards() {
        let l = lister(["/h/.ssh/config": """
            # comment
            Host ubuntu2204
              HostName 10.0.0.2
            Host debian_NAS  pc   # trailing comment
            Host *.corp !bad gw-?
            host=lowercase
            Host = spaced
            Host "quoted name"
            Match host foo
            Host *
            Host ubuntu2204
            """])
        #expect(l.hosts() == ["ubuntu2204", "debian_NAS", "pc", "lowercase", "spaced", "quoted name"])
    }

    @Test func followsIncludesRelativeAbsoluteAndGlob() {
        let l = lister([
            "/h/.ssh/config": "Include conf.d/*\nInclude ~/extra.conf\nInclude /etc/ssh/x.conf\nHost main",
            "/h/.ssh/conf.d/b": "Host b",
            "/h/.ssh/conf.d/a": "Host a\nInclude conf.d/*",
            "/h/extra.conf": "Host extra",
            "/etc/ssh/x.conf": "Host sys",
        ], globs: ["/h/.ssh/conf.d/*": ["/h/.ssh/conf.d/b", "/h/.ssh/conf.d/a"]])
        #expect(l.hosts() == ["a", "b", "extra", "sys", "main"])
    }

    @Test func missingConfigIsEmpty() {
        #expect(lister([:]).hosts().isEmpty)
    }

    @Test func effectiveConfig() {
        let c = SSHEffectiveConfig(sshGOutput: """
            user linos
            hostname 100.95.104.32
            port 22
            proxyjump none
            controlmaster false
            """)
        #expect(c == SSHEffectiveConfig(hostname: "100.95.104.32", user: "linos", port: 22, proxyJump: nil))
        #expect(c.summary == "linos@100.95.104.32")
        let j = SSHEffectiveConfig(sshGOutput: "hostname h\nport 2222\nproxyjump bastion\n")
        #expect(j.summary == "h:2222 via bastion")
    }
}
