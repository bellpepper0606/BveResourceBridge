// Probe — isolated BveEX-plugin-host harness for the BVE6-neutral tests.
//
// Uses ONLY the official BveEx.PluginHost public API (verified present in the
// installed 2.0.50204.1 DLL by read-only reflection):
//   - App.CreateInstance(Process, Assembly, Assembly, Assembly)  (App.cs:55)
//   - new PluginBuilder(IBveHacker, IExtensionSet, IPluginSet, string, string) (PluginBuilder.cs:19)
// and constructs the REAL extension assembly, then reads PluginBase.Description.
//
// Fake BVE stand-ins are version-stub assemblies (BveFake<spec>.dll) or an
// in-memory AssemblyBuilder assembly with a NULL Version ("null" spec).
// "none" skips App.CreateInstance entirely (App.Instance == null).
//
// Usage: Probe.exe <spec> <extensionDll> <lappDir> <outDir>
//   spec   : 40|57|58|59|60|61|70|NoVersion|null|none
//   lappDir: process-local BVE6N_LAPP value — the dummy BridgeRoot used by the
//            TEST-BUILD copies of the extension only (production build ignores it).
//   outDir : UTF-8 evidence file is written here; stdout stays ASCII-safe
//            (description is emitted as hex code points).
//
// Machine-readable output lines (parsed by run-tests.ps1):
//   probe start spec=... bits=... clr=... ext=...
//   pluginhost=... version=...
//   ext-pe=machine=... managed=... corflags=... ILOONLY=... 32BITREQUIRED=...
//   bve-version=...|<NULL>
//   app-initialized=... App.BveVersion=...
//   ctor=ok|THREW ...
//   description-cp=0042 0056 ...   (also description=<text> in the UTF-8 file)
//   plugin-type=... name=... version=...
//   tick=ok dispose=ok
//   env-after DXVK_LOG_PATH=... DXVK_CAPTURE_PATH=...
//   module-check d3d9=<bool> client=<bool>
//   servers NvRemixBridge count=<n> (informational only)
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Reflection.Emit;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

using BveEx.PluginHost;
using BveEx.PluginHost.Plugins;

static class Probe
{
    static StringBuilder evidence = new StringBuilder();

    static void Out(string line)
    {
        Console.WriteLine(line);
        evidence.AppendLine(line);
    }

    static void OutDescription(string value)
    {
        StringBuilder cp = new StringBuilder();
        foreach (char c in value)
        {
            if (cp.Length > 0) cp.Append(' ');
            cp.Append(((int)c).ToString("X4"));
        }
        Out("description-cp=" + cp.ToString());
        evidence.AppendLine("description=<text> " + value);
    }

    static int Main(string[] args)
    {
        // Self-test mode: exercise the PURE path-verification logic (no App init, no LoadFrom, no
        // child process; CWD-independent) against synthetic cases. Exits 0 iff all hold.
        if (args.Length >= 1 && args[0] == "--selftest")
            return RunSelfTest();

        if (args.Length < 4)
        {
            Console.WriteLine("usage: Probe.exe <spec> <extensionDll> <lappDir> <outDir> [extKind] [expectedSha256]");
            Console.WriteLine("  extKind: production | test58 | ref58   (default: production)");
            Console.WriteLine("  expectedSha256: required (64 hex) when extKind is a redirected test/reference copy on a 5.8-x86 host");
            return 2;
        }
        string spec = args[0];
        string extDll = Path.GetFullPath(args[1]);
        string lappDir = Path.GetFullPath(args[2]);
        string outDir = Path.GetFullPath(args[3]);
        string extKind = (args.Length > 4) ? args[4] : "production";
        string expectedSha = (args.Length > 5) ? args[5].ToUpperInvariant() : "";

        // spec is restricted to a FIXED set; an unknown spec is rejected on stdout only (no outDir
        // creation, no evidence write), and unvalidated input is never used in an evidence name.
        string[] validSpecs = { "40", "57", "58", "59", "60", "61", "70", "NoVersion", "null", "none" };
        if (Array.IndexOf(validSpecs, spec) < 0)
        {
            Console.WriteLine("RESULT INVALID-SPEC spec=" + spec);
            return 2;
        }
        // outDir is NOT created here; it is created only after the path/SHA checks pass, so an
        // invalid outDir is never pre-created or written to. Path-check failures go to stdout only.

        // Dummy BridgeRoot for TEST-BUILD extension copies (production build never reads it).
        Environment.SetEnvironmentVariable("BVE6N_LAPP", lappDir, EnvironmentVariableTarget.Process);

        Out("probe start spec=" + spec + " bits=" + (IntPtr.Size * 8) +
            " clr=" + Environment.Version + " ext=" + extDll);
        Out("env-before DXVK_LOG_PATH=" + (Environment.GetEnvironmentVariable("DXVK_LOG_PATH") ?? "<unset>") +
            " DXVK_CAPTURE_PATH=" + (Environment.GetEnvironmentVariable("DXVK_CAPTURE_PATH") ?? "<unset>"));

        // Force PluginHost load from the probe's own directory FIRST, so the
        // extension's reference binds to this exact instance.
        Type appType = typeof(App);
        Out("pluginhost=" + appType.Assembly.Location + " version=" + appType.Assembly.GetName().Version);

        // ---- PURE path/SHA verification (no assembly load, no App init; CWD-independent) ----
        // WorkDir = parent of the probe's own directory (the probe lives in <WorkDir>\build).
        string workDir = Path.GetFullPath(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, ".."));
        List<PathCheck> pathChecks = VerifyExtensionPaths(workDir, extKind, extDll, outDir, lappDir, expectedSha);
        bool pathOk = true;
        foreach (PathCheck c in pathChecks)
        {
            Out("preload " + c.Name + "=" + (c.Ok ? "ok" : "FAIL") + " | " + c.Detail);
            if (!c.Ok) pathOk = false;
        }
        if (!pathOk)
        {
            // Path-check failure: stdout only — do NOT create/write outDir or evidence here.
            Out("RESULT PRELOAD-FAIL");
            return 4;
        }
        // SHA-256 match against the real file — REQUIRED for ALL three kinds (format checked above).
        string preActualSha = Sha256OfFile(extDll);
        bool preShaMatch = string.Equals(preActualSha, expectedSha, StringComparison.OrdinalIgnoreCase);
        Out("preload sha-match=" + (preShaMatch ? "ok" : "FAIL") + " actual=" + preActualSha);
        if (!preShaMatch)
        {
            Out("RESULT PRELOAD-FAIL");
            return 4;
        }
        // Paths + SHA validated: now (and only now) create outDir and continue.
        Directory.CreateDirectory(outDir);
        // The extension is NOT loaded here; Assembly.LoadFrom happens only after the App version /
        // bits / kind guard below has passed, so an unverified or mis-kinded assembly never executes.

        // ---- BVE stand-in ----
        Assembly bveAsm = null;
        string stubDir = AppDomain.CurrentDomain.BaseDirectory;
        switch (spec)
        {
            case "none":
                break;
            case "null":
                AssemblyName an = new AssemblyName("BveFakeNullVersion"); // Version stays null
                bveAsm = AssemblyBuilder.DefineDynamicAssembly(an, AssemblyBuilderAccess.Run);
                break;
            default:
                bveAsm = Assembly.LoadFrom(Path.Combine(stubDir, "BveFake" + spec + ".dll"));
                break;
        }
        Out("bve-version=" + (bveAsm == null ? "<none>" :
            (bveAsm.GetName().Version == null ? "<NULL>" : bveAsm.GetName().Version.ToString())));

        Assembly launcherAsm = Assembly.LoadFrom(Path.Combine(stubDir, "FakeLauncher.dll"));
        Assembly bveExAsm = Assembly.LoadFrom(Path.Combine(stubDir, "BveFakeEx.dll"));
        if (spec != "none")
            App.CreateInstance(null, bveAsm, launcherAsm, bveExAsm);
        Out("app-initialized=" + App.IsInitialized +
            " App.BveVersion=" + (App.Instance != null && App.Instance.BveVersion != null ? App.Instance.BveVersion.ToString() : "<null>") +
            " App.BveExVersion=" + (App.Instance != null && App.Instance.BveExVersion != null ? App.Instance.BveExVersion.ToString() : "<null>"));

        // ---- kind guard using the REAL App version + process bits (BEFORE loading the extension) ----
        // production is allowed ONLY on a non-5.8-x86 host; test58 / ref58 (redirected working
        // copies) are allowed ONLY on a real 5.8-x86 host. Any other combination is rejected.
        Version guardBve = (App.Instance != null) ? App.Instance.BveVersion : null;
        bool is58x86 = (IntPtr.Size == 4 && guardBve != null && guardBve.Major == 5 && guardBve.Minor == 8);
        Out("guard-bve-version=" + (guardBve == null ? "<null>" : guardBve.ToString()) + " bits=" + (IntPtr.Size * 8) + " extKind=" + extKind);
        if (extKind == "production")
        {
            if (is58x86)
            {
                Out("guard=REJECTED kind=production reason=production-must-not-run-active-5.8-x86-path");
                Out("RESULT GUARD-FAIL");
                Out("evidence=" + WriteEvidence(outDir, spec));
                return 3;
            }
            Out("guard=ALLOWED kind=production reason=not-5.8-x86");
        }
        else // test58 / ref58 (kind-valid already enforced in the pure path checks)
        {
            if (!is58x86)
            {
                Out("guard=REJECTED kind=" + extKind + " reason=redirected-copy-requires-real-5.8-x86-host");
                Out("RESULT GUARD-FAIL");
                Out("evidence=" + WriteEvidence(outDir, spec));
                return 3;
            }
            Out("guard=ALLOWED kind=" + extKind + " reason=real-5.8-x86");
        }

        // ---- ONLY NOW load the extension (pure path + SHA + kind guard all passed) ----
        Assembly extAsm = Assembly.LoadFrom(extDll);
        try { Out("ext-pe=" + GetPeArchInfo(extDll)); }
        catch (Exception ex) { Out("ext-pe=FAILED " + ex.Message); }
        Out("ext-version=" + extAsm.GetName().Version);

        // ---- Construct the REAL extension via the official builder ----
        Type t = extAsm.GetType("BveResourceBridge.Extension.ExtensionMain", true);
        Out("ext-type=" + t.FullName);
        PluginBuilder builder = new PluginBuilder(null, null, null, "bve6-neutral-probe", extDll);
        object inst = null;
        try
        {
            inst = Activator.CreateInstance(t, builder);
            Out("ctor=ok");
        }
        catch (Exception ex)
        {
            Out("ctor=THREW " + ex.GetType().FullName + ": " + ex.Message);
            Exception inner = ex;
            while (inner.InnerException != null)
            {
                inner = inner.InnerException;
                Out("ctor-inner " + inner.GetType().FullName + ": " + inner.Message);
                if (inner is MissingMethodException || inner is MissingMemberException)
                {
                    foreach (ConstructorInfo ci in t.GetConstructors())
                        Out("ctor-available " + ci);
                    Out("builder-type " + builder.GetType().FullName + " from " + builder.GetType().Assembly.Location);
                    Out("ext-pluginbuilder-ref " + typeof(PluginBuilder).FullName + " from " + typeof(PluginBuilder).Assembly.Location);
                }
            }
        }

        PluginBase pb = inst as PluginBase;
        if (pb != null)
        {
            OutDescription(pb.Description);
            Out("plugin-type=" + pb.PluginType);
            Out("name=" + pb.Name);
            Out("version=" + pb.Version);
            try { pb.Tick(TimeSpan.Zero); Out("tick=ok"); }
            catch (Exception ex) { Out("tick=THREW " + ex.GetType().FullName + ": " + ex.Message); }
            try { pb.Dispose(); Out("dispose=ok"); }
            catch (Exception ex) { Out("dispose=THREW " + ex.GetType().FullName + ": " + ex.Message); }
        }
        else
        {
            Out("instance=NOT-PluginBase");
        }

        // ---- Side-effect checks (process-local) ----
        Out("env-after DXVK_LOG_PATH=" + (Environment.GetEnvironmentVariable("DXVK_LOG_PATH") ?? "<unset>") +
            " DXVK_CAPTURE_PATH=" + (Environment.GetEnvironmentVariable("DXVK_CAPTURE_PATH") ?? "<unset>"));

        // Module enumeration is a HARD gate: if the module list cannot be enumerated, the result is
        // unknown — save evidence and exit NON-ZERO without emitting the normal module-check success
        // line (so the runner can never misread an enumeration failure as "no native modules = ok").
        bool d3d9 = false, client = false;
        bool moduleEnumOk = true;
        try
        {
            using (Process self = Process.GetCurrentProcess())
                foreach (ProcessModule m in self.Modules)
                {
                    string n = m.ModuleName;
                    if (string.Equals(n, "d3d9.dll", StringComparison.OrdinalIgnoreCase))
                    { d3d9 = true; Out("module d3d9 loaded from " + m.FileName); }
                    if (string.Equals(n, "BveResourceBridge.x86.dll", StringComparison.OrdinalIgnoreCase))
                    { client = true; Out("module CLIENT loaded from " + m.FileName); }
                }
        }
        catch (Exception ex)
        {
            moduleEnumOk = false;
            Out("module-enum-failed " + ex.GetType().FullName + ": " + ex.Message);
            Out("RESULT MODULE-ENUM-FAIL");
            Out("evidence=" + WriteEvidence(outDir, spec));
            return 5;
        }
        Out("module-check d3d9=" + d3d9 + " client=" + client);

        // Parallel-server gate: if the NvRemixBridge process list cannot be enumerated, OR a server
        // is already running (count > 0), the run must NOT continue.
        int serverCount;
        try
        {
            Process[] ps = Process.GetProcessesByName("NvRemixBridge");
            serverCount = ps.Length;
            foreach (Process p in ps) p.Dispose();
        }
        catch (Exception ex)
        {
            Out("server-enum-failed " + ex.GetType().FullName + ": " + ex.Message);
            Out("RESULT SERVER-ENUM-FAIL");
            Out("evidence=" + WriteEvidence(outDir, spec));
            return 6;
        }
        Out("servers NvRemixBridge count=" + serverCount);
        if (serverCount > 0)
        {
            Out("RESULT SERVER-PRESENT count=" + serverCount);
            Out("evidence=" + WriteEvidence(outDir, spec));
            return 7;
        }

        Out("evidence=" + WriteEvidence(outDir, spec));
        return 0;
    }

    // Write the accumulated evidence to the run directory and return its path.
    static string WriteEvidence(string outDir, string spec)
    {
        string evPath = Path.Combine(outDir, "probe-" + spec + "-" + (IntPtr.Size * 8) + ".txt");
        File.WriteAllText(evPath, evidence.ToString(), Encoding.UTF8);
        return evPath;
    }

    // SHA-256 of a file (hex uppercase); used by the 5.8-x86 active-path guard.
    static string Sha256OfFile(string path)
    {
        using (SHA256 sha = SHA256.Create())
        using (FileStream fs = File.OpenRead(path))
        {
            StringBuilder sb = new StringBuilder();
            foreach (byte b in sha.ComputeHash(fs)) sb.Append(b.ToString("X2"));
            return sb.ToString();
        }
    }

    // One pure path-verification result row.
    sealed class PathCheck { public string Name; public bool Ok; public string Detail; }

    // PURE path verification — no assembly load, no App init, no file reads except the SHA-format
    // check; CWD-independent given absolute paths. Returns one row per check so the same code can
    // be exercised by --selftest without launching anything.
    static List<PathCheck> VerifyExtensionPaths(string workDir, string extKind, string extDll, string outDir, string lappDir, string expectedSha)
    {
        List<PathCheck> checks = new List<PathCheck>();
        // (1) kind must be one of the three recognized kinds; anything else is rejected outright.
        bool kindOk = (extKind == "production" || extKind == "test58" || extKind == "ref58");
        checks.Add(new PathCheck { Name = "kind-valid", Ok = kindOk, Detail = extKind });
        if (!kindOk) return checks;
        // (2) extension path must EXACTLY equal the per-kind absolute path under WorkDir (fixed name included).
        string expectedRel = (extKind == "production") ? @"subject\BveResourceBridge.Extension.dll"
                           : (extKind == "test58")      ? @"build\BveResourceBridge.Extension.test58.dll"
                           :                             @"build\BveResourceBridge.Extension.ref58.dll";
        string expectedAbs = Path.GetFullPath(Path.Combine(workDir, expectedRel));
        bool pathOk = string.Equals(Path.GetFullPath(extDll), expectedAbs, StringComparison.OrdinalIgnoreCase);
        checks.Add(new PathCheck { Name = "ext-path-exact", Ok = pathOk, Detail = extDll + " == " + expectedAbs });
        // (3) SHA-256 required (64 hex) for ALL three kinds.
        bool shaFmt = !string.IsNullOrEmpty(expectedSha) && Regex.IsMatch(expectedSha, "^[0-9A-F]{64}$");
        checks.Add(new PathCheck { Name = "sha-required-64hex", Ok = shaFmt, Detail = expectedSha });
        // (4) out at <WorkDir>\probe-out\<scenario>, lapp at <WorkDir>\lapp\<scenario>, SAME scenario.
        string outParent = Path.GetFullPath(Path.Combine(workDir, "probe-out"));
        string lappParent = Path.GetFullPath(Path.Combine(workDir, "lapp"));
        bool outOk = string.Equals(Path.GetDirectoryName(Path.GetFullPath(outDir)), outParent, StringComparison.OrdinalIgnoreCase);
        bool lappOk = string.Equals(Path.GetDirectoryName(Path.GetFullPath(lappDir)), lappParent, StringComparison.OrdinalIgnoreCase);
        bool sameScenario = string.Equals(Path.GetFileName(Path.GetFullPath(outDir)), Path.GetFileName(Path.GetFullPath(lappDir)), StringComparison.OrdinalIgnoreCase);
        checks.Add(new PathCheck { Name = "out-under-workdir", Ok = outOk, Detail = outDir });
        checks.Add(new PathCheck { Name = "lapp-under-workdir", Ok = lappOk, Detail = lappDir });
        checks.Add(new PathCheck { Name = "same-scenario", Ok = sameScenario, Detail = Path.GetFileName(Path.GetFullPath(outDir)) + " == " + Path.GetFileName(Path.GetFullPath(lappDir)) });
        return checks;
    }

    // Self-test of the PURE path logic (no App init, no LoadFrom, no child process). Exercises the
    // correct three kinds plus the rejection cases (different dir / wrong kind / missing SHA).
    static int RunSelfTest()
    {
        string work = Path.GetFullPath(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "selftest-workdir"));
        int failures = 0;
        string sha64 = new string('A', 64);
        // Case A: the three correct kinds must PASS every structural check.
        string[][] correct = new[] {
            new[] { "production", @"subject\BveResourceBridge.Extension.dll" },
            new[] { "test58",      @"build\BveResourceBridge.Extension.test58.dll" },
            new[] { "ref58",       @"build\BveResourceBridge.Extension.ref58.dll" } };
        foreach (string[] kc in correct)
        {
            string ext = Path.GetFullPath(Path.Combine(work, kc[1]));
            string outD = Path.GetFullPath(Path.Combine(work, "probe-out", "SCEN"));
            string lappD = Path.GetFullPath(Path.Combine(work, "lapp", "SCEN"));
            foreach (PathCheck c in VerifyExtensionPaths(work, kc[0], ext, outD, lappD, sha64))
                if (!c.Ok) { Console.WriteLine("SELFTEST-FAIL correct-kind " + kc[0] + " " + c.Name + " " + c.Detail); failures++; }
        }
        // Case B: wrong kind rejected.
        foreach (PathCheck c in VerifyExtensionPaths(work, "bogus",
                Path.GetFullPath(Path.Combine(work, @"subject\BveResourceBridge.Extension.dll")),
                Path.GetFullPath(Path.Combine(work, @"probe-out\S")), Path.GetFullPath(Path.Combine(work, @"lapp\S")), sha64))
            if (c.Name == "kind-valid" && c.Ok) { Console.WriteLine("SELFTEST-FAIL wrong-kind-not-rejected"); failures++; }
        // Case C: different dir rejected (ext not at the per-kind path).
        foreach (PathCheck c in VerifyExtensionPaths(work, "production",
                Path.GetFullPath(Path.Combine(work, @"elsewhere\BveResourceBridge.Extension.dll")),
                Path.GetFullPath(Path.Combine(work, @"probe-out\S")), Path.GetFullPath(Path.Combine(work, @"lapp\S")), sha64))
            if (c.Name == "ext-path-exact" && c.Ok) { Console.WriteLine("SELFTEST-FAIL different-dir-not-rejected"); failures++; }
        // Case D: missing SHA rejected.
        foreach (PathCheck c in VerifyExtensionPaths(work, "production",
                Path.GetFullPath(Path.Combine(work, @"subject\BveResourceBridge.Extension.dll")),
                Path.GetFullPath(Path.Combine(work, @"probe-out\S")), Path.GetFullPath(Path.Combine(work, @"lapp\S")), ""))
            if (c.Name == "sha-required-64hex" && c.Ok) { Console.WriteLine("SELFTEST-FAIL missing-sha-not-rejected"); failures++; }
        Console.WriteLine(failures == 0 ? "SELFTEST PASS" : ("SELFTEST FAIL count=" + failures));
        return failures == 0 ? 0 : 1;
    }

    // Minimal PE/CLI header reader (net48 has no AssemblyName.GetProcessorArchitecture):
    // reports the COFF machine and the COR20 header flags. AnyCPU/MSIL means
    // ILOONLY=1 and 32BITREQUIRED=0.
    static string GetPeArchInfo(string path)
    {
        byte[] b = File.ReadAllBytes(path);
        int pe = BitConverter.ToInt32(b, 0x3C);
        if (pe <= 0 || pe + 24 >= b.Length) return "bad-PE";
        ushort machine = BitConverter.ToUInt16(b, pe + 4);
        ushort magic = BitConverter.ToUInt16(b, pe + 24);
        int opt = pe + 24;
        int dataDirOff = (magic == 0x20b) ? opt + 112 + 14 * 8 : opt + 96 + 14 * 8;
        uint cliRva = BitConverter.ToUInt32(b, dataDirOff);
        string result = "machine=0x" + machine.ToString("X4") + " magic=0x" + magic.ToString("X3");
        if (cliRva == 0) return result + " managed=no";
        int numSec = BitConverter.ToUInt16(b, pe + 6);
        int optSize = BitConverter.ToUInt16(b, pe + 20);
        int secStart = opt + optSize;
        uint cliOff = 0;
        for (int i = 0; i < numSec; i++)
        {
            int s = secStart + i * 40;
            uint va = BitConverter.ToUInt32(b, s + 12);
            uint vsize = BitConverter.ToUInt32(b, s + 8);
            uint raw = BitConverter.ToUInt32(b, s + 20);
            if (cliRva >= va && cliRva < va + vsize) { cliOff = raw + (cliRva - va); break; }
        }
        if (cliOff == 0) return result + " managed=unknown-section";
        uint corFlags = BitConverter.ToUInt32(b, (int)cliOff + 16);
        return result + " managed=yes corflags=0x" + corFlags.ToString("X8") +
               " ILOONLY=" + ((corFlags & 0x1) != 0) +
               " 32BITREQUIRED=" + ((corFlags & 0x2) != 0);
    }
}
