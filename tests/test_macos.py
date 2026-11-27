"""Exercise the installer and zsh commands in an isolated home directory."""

import os
import select
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
INSTALLER = ROOT / "install.sh"
SOURCE_LINE = "source ~/.zsh/proxy.zsh"


@unittest.skipIf(os.name == "nt", "Uses macOS/zsh shell commands.")
class MacProxyTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.bin = self.home / "bin"
        self.bin.mkdir()
        self.zshrc = self.home / ".zshrc"
        self.runtime = self.home / ".zsh" / "proxy.zsh"
        self.env = {
            "HOME": str(self.home),
            "PATH": f"{self.bin}:/usr/bin:/bin",
            "LC_ALL": "C",
            "PAYLOAD": str(ROOT / "proxy.zsh"),
        }
        self.stub("nc", 'echo "$*" >> "$HOME/nc.log"\nexit "${NC_EXIT:-0}"')
        self.stub("curl", '''
if [ "$1" = "-fsSL" ]; then
    if [ "${DOWNLOAD:-}" = interrupted ]; then echo partial > "$4"; exit 18; fi
    if [ "${DOWNLOAD:-}" = invalid ]; then echo 'if (' > "$4"; exit 0; fi
    cp "$PAYLOAD" "$4"
else
    printf '%s\\n' "$@" >> "$HOME/curl.log"
    printf '%s' "${HTTP_CODE:-204}"
    exit "${CURL_EXIT:-0}"
fi''')

    def stub(self, name, body):
        script = self.bin / name
        script.write_text("#!/bin/sh\n" + body + "\n")
        script.chmod(0o755)

    def invoke(self, args, *, stdin="", success=True, **env):
        result = subprocess.run(args, cwd=self.home, env={**self.env, **env},
                                input=stdin, capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def install(self, *args, piped=False, **options):
        if piped:
            return self.invoke(["bash", "-s", "--", *args], stdin=INSTALLER.read_text(), **options)
        return self.invoke(["bash", str(INSTALLER), *args], **options)

    def shell(self, script, **options):
        return self.invoke(["zsh", "-efc", 'source "$HOME/.zshrc"\n' + script], **options)

    def test_fresh_install_and_piped_override(self):
        self.install(piped=True)
        self.assertEqual(self.zshrc.read_text(), f"# auto-proxy\nAUTO_PROXY_PORT=7890\n{SOURCE_LINE}\n")
        self.assertFalse((self.home / "nc.log").exists())
        self.install("--port", "10808", piped=True)
        self.assertEqual(self.shell("proxy_port").splitlines()[-1], "10808")

    @unittest.skipUnless(sys.platform == "darwin", "Uses the macOS script(1) terminal.")
    def test_piped_installer_reads_answers_from_the_terminal(self):
        args = ["script", "-q", "/dev/null", "bash", "-c", 'cat "$1" | bash', "bash", str(INSTALLER)]
        with subprocess.Popen(args, cwd=self.home, env=self.env, stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as process:
            try:
                output = b""
                while b"Local mixed proxy port [7890]: " not in output:
                    self.assertTrue(select.select([process.stdout], [], [], 5)[0], output)
                    chunk = os.read(process.stdout.fileno(), 4096)
                    self.assertTrue(chunk, output)
                    output += chunk
                process.stdin.write(b"invalid\n10808\n")
                process.stdin.flush()
                self.assertEqual(process.wait(timeout=5), 0)
                self.assertIn(b"Invalid port 'invalid'", process.stdout.read())
            finally:
                if process.poll() is None:
                    process.kill()
        self.assertIn("AUTO_PROXY_PORT=10808\n", self.zshrc.read_text())

    def test_two_upgrades_migrate_a_legacy_port_and_preserve_dotfiles(self):
        self.runtime.parent.mkdir()
        self.runtime.write_text('_PROXY_PORT="10808"\ntouch "$HOME/ran-legacy-code"\n')
        dotfile = self.home / "dotfile"
        before = f"# {SOURCE_LINE}\nexport BEFORE=one\n"
        after = "export AFTER=two\n"
        dotfile.write_text(before + f"# auto-proxy\n{SOURCE_LINE}\n{SOURCE_LINE}\n" + after)
        dotfile.chmod(0o640)
        self.zshrc.symlink_to(dotfile.name)
        self.install()
        self.install()
        self.assertFalse((self.home / "ran-legacy-code").exists())
        self.assertTrue(self.zshrc.is_symlink())
        self.assertEqual(dotfile.stat().st_mode & 0o777, 0o640)
        self.assertEqual(dotfile.read_text(), before + f"# auto-proxy\nAUTO_PROXY_PORT=10808\n{SOURCE_LINE}\n" + after)
        self.assertIn("http://127.0.0.1:10808", self.shell('print -r -- "$HTTP_PROXY"'))

    def test_switch_sync_and_manual_commands(self):
        self.install("--port", "10808")
        output = self.shell('''
zsh -efc 'source "$HOME/.zshrc"; proxy_port 10809'
proxy_status
proxy_auto
print -r -- "$http_proxy $HTTP_PROXY $https_proxy $HTTPS_PROXY"
print -r -- "$all_proxy $ALL_PROXY $no_proxy $NO_PROXY"
proxy_off
[[ -z ${HTTP_PROXY-} && -z ${ALL_PROXY-} && -z ${NO_PROXY-} ]]
export NC_EXIT=1
proxy_on
print -r -- "$http_proxy"
''')
        self.assertIn("Configured proxy: http://127.0.0.1:10809\nCurrent shell: http://127.0.0.1:10808", output)
        self.assertIn(" ".join(["http://127.0.0.1:10809"] * 4), output)
        self.assertIn(" ".join(["socks5://127.0.0.1:10809"] * 2 + ["localhost,127.0.0.1,::1"] * 2), output)
        self.assertTrue(output.rstrip().endswith("http://127.0.0.1:10809"))
        self.assertIn("--proxy\nhttp://127.0.0.1:10809\n--noproxy\n\n", (self.home / "curl.log").read_text())
        self.assertEqual(self.shell("proxy_port").splitlines()[-1], "10809")

    def test_invalid_input_preserves_file_and_current_environment(self):
        self.install("--port", "65535")
        original = self.zshrc.read_bytes()
        for port in ("0", "65536", "abc", ""):
            self.assertIn("1 to 65535", self.install("--port", port, success=False))
        output = self.shell('if proxy_port abc; then exit 2; fi\nprint -r -- "$HTTP_PROXY"')
        self.assertIn("http://127.0.0.1:65535", output)
        self.assertEqual(self.zshrc.read_bytes(), original)
        self.assertIn("Saved proxy port 1.", self.shell("proxy_port 0001"))

    def test_failed_save_keeps_the_active_port(self):
        self.install("--port", "10808")
        self.stub("mv", 'echo "Could not write the file." >&2\nexit 1')
        output = self.shell("if proxy_port 10809; then exit 1; fi\nproxy_status")
        self.assertIn("Configured proxy: http://127.0.0.1:10808", output)
        self.assertIn("Current shell: http://127.0.0.1:10808", output)
        self.assertNotIn("Saved proxy port", output)

    def test_offline_save_and_distinct_network_failures(self):
        self.install()
        offline = self.shell('proxy_port 8080\nproxy_status', NC_EXIT="1")
        self.assertIn("Saved proxy port 8080.", offline)
        self.assertIn("Cannot connect to 127.0.0.1:8080", offline)
        self.assertIn("Current shell: inactive", offline)
        self.assertFalse((self.home / "curl.log").exists())
        for env, reason in [({"CURL_EXIT": "28"}, "timed out after 2s"),
                            ({"CURL_EXIT": "7"}, "failed"),
                            ({"HTTP_CODE": "200"}, "returned HTTP 200")]:
            with self.subTest(env=env):
                output = self.shell("proxy_status", **env)
                self.assertIn(reason, output)
                self.assertIn("Current shell: inactive", output)

    def test_bad_download_preserves_existing_installation(self):
        self.install("--port", "8080")
        original = self.runtime.read_bytes(), self.zshrc.read_bytes()
        for failure in ("interrupted", "invalid"):
            self.install("--port", "7891", piped=True, DOWNLOAD=failure, success=False)
            self.assertEqual((self.runtime.read_bytes(), self.zshrc.read_bytes()), original)
        self.assertFalse(list(self.runtime.parent.glob(".auto-proxy-install.*")))

    def test_each_partial_install_rolls_back(self):
        self.zshrc.write_text("export PRESERVED=yes\n")
        self.stub("mv", '''
for target do :; done
if [ "$target" = "$FAIL_TARGET" ]; then exit 1; fi
exec /bin/mv "$@"''')
        self.install("--port", "1234", FAIL_TARGET=str(self.zshrc.resolve()), success=False)
        self.assertFalse(self.runtime.exists())
        self.assertEqual(self.zshrc.read_text(), "export PRESERVED=yes\n")
        self.install("--port", "10808")
        original = self.zshrc.read_bytes(), self.runtime.read_bytes()
        self.install("--port", "1234", FAIL_TARGET=str(self.runtime.resolve()), success=False)
        self.assertEqual((self.zshrc.read_bytes(), self.runtime.read_bytes()), original)

    def test_concurrent_writers_leave_one_working_block(self):
        self.install()
        self.shell("proxy_port 10001 &\nfirst=$!\nproxy_port 10002 &\nsecond=$!\nwait $first\nwait $second")
        port = self.shell("proxy_port").splitlines()[-1]
        self.assertIn(port, ("10001", "10002"))
        self.assertEqual(self.zshrc.read_text(), f"# auto-proxy\nAUTO_PROXY_PORT={port}\n{SOURCE_LINE}\n")


if __name__ == "__main__":
    unittest.main()
