"""Exercise the Windows entry points with PowerShell 5.1 or pwsh, using a disposable profile."""

import base64
import codecs
import os
import shutil
import subprocess
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
ENGINE = os.getenv("AUTO_PROXY_TEST_POWERSHELL") or shutil.which("pwsh") or shutil.which("powershell.exe")
HOOK = ". (Join-Path $HOME '.powershell/proxy.ps1')"
PRELUDE = r'''
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
if ([IO.Path]::GetFullPath($HOME) -ne [IO.Path]::GetFullPath($env:TEST_HOME)) {
    throw 'Expected an isolated test home.'
}
$PROFILE.CurrentUserAllHosts = $env:TEST_PROFILE
'''
DOWNLOAD = r'''
function Invoke-WebRequest {
    param($Uri, $OutFile, [switch]$UseBasicParsing)
    if ($Uri -ne 'https://raw.githubusercontent.com/HangLark/auto-proxy/main/proxy.ps1') { throw 'Unexpected URL.' }
    if ($env:DOWNLOAD -eq 'interrupted') { [IO.File]::WriteAllText($OutFile, 'partial'); throw 'Download interrupted.' }
    if ($env:DOWNLOAD -eq 'syntax') { [IO.File]::WriteAllText($OutFile, 'if ('); return }
    [IO.File]::Copy($env:TEST_PAYLOAD, $OutFile)
}
'''
COMMANDS = r'''
. (Join-Path $HOME '.powershell/proxy.ps1') -AutoProxySkipProbe
function Test-AutoProxyListener ([int]$Port) { return $env:LISTENER -ne 'closed' }
function curl.exe {
    [IO.File]::WriteAllLines((Join-Path $HOME 'curl.args'), [string[]]$args)
    $global:LASTEXITCODE = [int]$env:CURL_EXIT
    if ($env:HTTP_CODE) { $env:HTTP_CODE } else { '204' }
}
'''


@unittest.skipUnless(ENGINE, "Requires PowerShell (pwsh or powershell.exe).")
class WindowsProxyTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.profile = self.home / "Documents" / "PowerShell" / "profile.ps1"
        self.runtime = self.home / ".powershell" / "proxy.ps1"
        self.env = {**os.environ, "HOME": str(self.home), "USERPROFILE": str(self.home),
                    "TEST_HOME": str(self.home), "TEST_PROFILE": str(self.profile),
                    "TEST_INSTALLER": str(ROOT / "install.ps1"), "TEST_PAYLOAD": str(ROOT / "proxy.ps1"),
                    "POWERSHELL_TELEMETRY_OPTOUT": "1", "DOTNET_CLI_HOME": str(self.home),
                    "CURL_EXIT": "0", "HTTP_CODE": "204", "LISTENER": "open"}

    def run_ps(self, code, *, success=True, **env):
        command = base64.b64encode((PRELUDE + code).encode("utf-16-le")).decode("ascii")
        result = subprocess.run([ENGINE, "-NoLogo", "-NoProfile", "-NonInteractive", "-OutputFormat", "Text",
                                 "-EncodedCommand", command],
                                env={**self.env, **env}, cwd=self.home, capture_output=True, timeout=20)
        output = (result.stdout + result.stderr).decode("utf-8", errors="replace")
        self.assertEqual(result.returncode == 0, success, output)
        return output

    def install(self, port=None, *, online=False, **options):
        args = "" if port is None else " -Port $env:REQUESTED_PORT"
        if online:
            source = "[IO.File]::ReadAllText($env:TEST_INSTALLER)"
            command = source + " | iex" if port is None else f"& ([scriptblock]::Create({source})){args}"
            command = DOWNLOAD + command
        else:
            command = "& $env:TEST_INSTALLER" + args
        return self.run_ps(command, REQUESTED_PORT="" if port is None else str(port), **options)

    def test_online_entry_points_and_local_port_change(self):
        self.install(online=True)
        self.assertIn("$AUTO_PROXY_PORT = 7890", self.profile.read_text(encoding="utf-8-sig"))
        self.install("10808", online=True)
        output = self.run_ps(COMMANDS + """
proxy_auto
& $env:TEST_INSTALLER -Port 10809
proxy_status
proxy_auto
"HTTP=$env:HTTP_PROXY HTTPS=$env:HTTPS_PROXY BYPASS=$env:NO_PROXY"
proxy_port 00080
proxy_off
if ($env:HTTP_PROXY -or $env:HTTPS_PROXY -or $env:NO_PROXY) { throw 'Proxy variables still set.' }
proxy_on
"ACTIVE=$env:HTTP_PROXY"
""")
        self.assertIn("Configured proxy: http://127.0.0.1:10809", output)
        self.assertIn("Current shell: http://127.0.0.1:10808", output)
        self.assertIn("HTTP=http://127.0.0.1:10809 HTTPS=http://127.0.0.1:10809 BYPASS=localhost,127.0.0.1,::1", output)
        self.assertIn("ACTIVE=http://127.0.0.1:80", output)
        self.assertIn("SAVED=80", self.run_ps('. $PROFILE.CurrentUserAllHosts; "SAVED=$(proxy_port)"'))

    def test_legacy_upgrade_preserves_utf16_profile_and_ignores_quoted_hooks(self):
        self.runtime.parent.mkdir()
        self.runtime.write_text('$ProxyPort = "10808"\nthrow "Legacy runtime executed."\n')
        legacy_hook = f'. "{self.runtime}"'
        prefix = f"# 用户配置\r\n$example = @'\r\n{legacy_hook}\r\n'@\r\n# {legacy_hook}\r\n"
        self.profile.parent.mkdir(parents=True)
        self.profile.write_bytes(codecs.BOM_UTF16_LE + (prefix + f"# auto-proxy\r\n{legacy_hook}\r\n{legacy_hook}\r\n").encode("utf-16-le"))
        self.install()
        upgraded = self.profile.read_bytes()
        self.install()
        self.assertEqual(self.profile.read_bytes(), upgraded)
        self.assertTrue(upgraded.startswith(codecs.BOM_UTF16_LE + prefix.encode("utf-16-le")))
        text = upgraded.decode("utf-16")
        self.assertEqual(text.count(HOOK), 1)
        self.assertIn(f"$AUTO_PROXY_PORT = 10808\r\n{HOOK}", text)
        self.assertIn("SAVED=10808", self.run_ps(COMMANDS + '"SAVED=$(proxy_port)"'))

    def test_shared_runtime_migrates_the_second_edition(self):
        self.runtime.parent.mkdir()
        self.runtime.write_text("$ProxyPort = 3128\n")
        legacy_profile = self.profile.parent.parent / "WindowsPowerShell" / self.profile.name
        legacy_profile.parent.mkdir(parents=True)
        legacy_profile.write_text(f'# auto-proxy\n. "{self.runtime}"\n')
        self.install()
        self.assertIn("SAVED=3128", self.run_ps(COMMANDS + '"SAVED=$(proxy_port)"', TEST_PROFILE=str(legacy_profile)))
        self.install(TEST_PROFILE=str(legacy_profile))
        self.assertIn("$AUTO_PROXY_PORT = 3128", legacy_profile.read_text(encoding="utf-8-sig"))

    def test_invalid_values_preserve_active_and_saved_settings(self):
        self.install("65535")
        original = self.profile.read_bytes()
        for value in ("0", "65536", "1.5", "abc", ""):
            with self.subTest(value=value):
                self.assertIn("1 to 65535", self.install(value, success=False))
        out = self.run_ps(COMMANDS + """
proxy_on
try { proxy_port 65536 } catch { Write-Host $_.Exception.Message }
proxy_status
""")
        self.assertIn("Current shell: http://127.0.0.1:65535", out)
        self.assertEqual(self.profile.read_bytes(), original)

    def test_online_installer_preserves_caller_variables(self):
        code = DOWNLOAD + """
$Port = 'my existing value'
$ErrorActionPreference = 'Continue'
[IO.File]::ReadAllText($env:TEST_INSTALLER) | iex
if ($Port -cne 'my existing value' -or $ErrorActionPreference -ne 'Continue') { throw 'Caller state changed.' }
if (Get-Command proxy_port -ErrorAction SilentlyContinue) { throw 'Installer loaded commands into the caller.' }
"""
        self.run_ps(code)

    def test_readonly_profile_keeps_saved_port_and_active_environment(self):
        self.install("10808")
        original = self.profile.read_bytes()
        self.profile.chmod(0o444)
        try:
            out = self.run_ps(COMMANDS + """
proxy_on
try { proxy_port 10809 } catch { Write-Output $_.Exception.Message }
proxy_status
""")
            self.assertIn("read-only", out)
            self.assertIn("Current shell: http://127.0.0.1:10808", out)
            self.assertEqual(self.profile.read_bytes(), original)
        finally:
            self.profile.chmod(0o600)

    def test_concurrent_writers_leave_one_consistent_hook(self):
        self.install()
        with ThreadPoolExecutor(max_workers=2) as pool:
            results = [pool.submit(self.run_ps, COMMANDS + f"proxy_port {port}") for port in (10001, 10002)]
            for result in results:
                result.result()
        text = self.profile.read_text(encoding="utf-8-sig")
        self.assertEqual(text.count(HOOK), 1)
        self.assertRegex(text, r"\$AUTO_PROXY_PORT = 1000[12]\n")

    def test_offline_save_and_connection_failures(self):
        self.install()
        out = self.run_ps(COMMANDS + "proxy_port 8080\nproxy_status", LISTENER="closed")
        self.assertIn("Saved proxy port 8080.", out)
        self.assertIn("Cannot connect to 127.0.0.1:8080", out)
        self.assertIn("Current shell: inactive", out)
        self.assertFalse((self.home / "curl.args").exists())
        for env, reason in (({"CURL_EXIT": "28"}, "timed out after 2s"),
                            ({"CURL_EXIT": "7"}, "failed"),
                            ({"HTTP_CODE": "200"}, "returned HTTP 200")):
            with self.subTest(env=env):
                out = self.run_ps(COMMANDS + "proxy_auto\nproxy_status", **env)
                self.assertIn(reason, out)
                self.assertIn("Current shell: inactive", out)
        args = (self.home / "curl.args").read_text(encoding="utf-8-sig").splitlines()
        self.assertEqual(args[args.index("--proxy") + 1], "http://127.0.0.1:8080")
        self.assertEqual(args[args.index("--noproxy") + 1], ",")

    def test_download_and_partial_install_failures(self):
        self.profile.parent.parent.mkdir(parents=True)
        self.profile.parent.touch()  # Prevent directory creation after the fresh runtime is staged.
        self.install("8080", success=False)
        self.assertFalse(self.runtime.exists())
        self.profile.parent.unlink()
        self.install("10808")
        original = self.runtime.read_bytes(), self.profile.read_bytes()
        for failure in ("interrupted", "syntax"):
            self.install("8080", online=True, DOWNLOAD=failure, success=False)
            self.assertEqual((self.runtime.read_bytes(), self.profile.read_bytes()), original)
        # Simulate a staged file disappearing just before the runtime replacement.
        broken = self.home / "missing-stage.ps1"
        broken.write_bytes(self.runtime.read_bytes() + b"\nif ($AutoProxySkipProbe) { [IO.File]::Delete($PSCommandPath) }\n")
        self.install("8080", online=True, TEST_PAYLOAD=str(broken), success=False)
        self.assertEqual((self.runtime.read_bytes(), self.profile.read_bytes()), original)
        self.assertFalse(list(self.runtime.parent.glob(".auto-proxy-*.ps1")))


if __name__ == "__main__":
    unittest.main()
