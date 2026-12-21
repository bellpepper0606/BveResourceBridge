// BridgeLoaderCore — shared loader/guard logic for the BveResourceBridge BveEX extension.
//
// This file is compiled UNCHANGED into both:
//   1) BveResourceBridge.Extension.dll  (the real BveEX extension, ExtensionMain.cs glue), and
//   2) LoaderTest.exe                   (x86 CLR4 SlimDX harness, LoaderTest.cs),
// so the independent test exercises the exact same code path as production.
//
// It has NO dependency on BveEx types (only BCL), so the harness can run without BVE/BveEX.
//
// Design requirements:
//   - Normally OFF: intervention only when an explicit config file exists that points at a
//     verified package (PackageDir + PairId must match the runtime manifest).
//   - Guards: x86 process, target EXE module name, BVE 5.x version, d3d9.dll already loaded
//     (incl. non-system path = possible existing proxy), double load of our client,
//     incomplete pair (client + .trex server), hash mismatch (mixed/tampered pair).
//   - Absolute paths only; LoadLibraryW with the full client path; never FreeLibrary.
//   - Dedicated log target: DXVK_LOG_PATH / DXVK_CAPTURE_PATH are set PROCESS-LOCALLY
//     (EnvironmentVariableTarget.Process) BEFORE LoadLibraryW. The x64 server inherits the
//     parent environment (CreateProcess lpEnvironment=NULL, util_process.cpp:47-57) and reads
//     the same variables (util_filesys.cpp:43, server/main.cpp:3518).
//     NOTE: the native side reads the variable with GetEnvironmentVariableA (ANSI, MAX_PATH)
//     and opens files with ANSI APIs, so the log path MUST be ASCII-only and < 240 chars.
//     If the dedicated log path cannot be set (non-ASCII / too long / creation failure),
//     the loader ABORTS the intervention and only records the reason:
//     do NOT fall back to CWD, which could touch existing rtx-remix files).
//   - Never silently succeeds: every outcome is reported through the log callback.
//
// C# 5 / .NET Framework 4.x compatible (compiled with Framework64\v4.0.30319\csc.exe).
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace BveResourceBridge
{
    public enum BridgeLoaderStatus
    {
        /// <summary>Normally off: no config file. Nothing touched.</summary>
        DisabledNoConfig,
        /// <summary>Config file unreadable/malformed, PackageDir not absolute, or PairId does not match the package manifest.</summary>
        FailedConfigInvalid,
        /// <summary>Process is not 32-bit (bridge client is x86).</summary>
        FailedNotX86,
        /// <summary>Main module is not the expected EXE (guard against loading into other hosts).</summary>
        FailedWrongExe,
        /// <summary>BVE version is null or not 5.x.</summary>
        FailedWrongBveVersion,
        /// <summary>Process module enumeration failed; cannot prove it is safe → do not intervene.</summary>
        FailedModuleScan,
        /// <summary>d3d9.dll is already loaded (first Direct3DCreate9 may have happened; possible existing proxy). Do not intervene.</summary>
        SkippedD3d9AlreadyLoaded,
        /// <summary>Our bridge client module is already loaded in this process. Do not load twice.</summary>
        SkippedDoubleLoad,
        /// <summary>Client DLL or .trex server missing in the package directory (incomplete pair).</summary>
        SkippedPairMissing,
        /// <summary>SHA-256 of client/server differs from the runtime manifest (mixed pair or tampering).</summary>
        SkippedPairHashMismatch,
        /// <summary>Dedicated log path unusable (non-ASCII/too long/creation failed). Intervention aborted; CWD not touched.</summary>
        FailedLogPathUnusable,
        /// <summary>LoadLibraryW failed (see Details for Win32 error).</summary>
        FailedLoadLibrary,
        /// <summary>Client loaded successfully. The caller must NOT FreeLibrary this handle.</summary>
        Loaded
    }

    public sealed class BridgeLoaderOptions
    {
        /// <summary>Main module name this loader is allowed to act in (e.g. "BveTs.exe").</summary>
        public string ExpectedExeModuleName = "BveTs.exe";

        /// <summary>BVE assembly version to require 5.x for. Null → version guard fails closed.</summary>
        public Version ExpectedBveVersion;

        /// <summary>Explicit-enable config file (normally %LOCALAPPDATA%\BveResourceBridge\config.txt).</summary>
        public string ConfigFilePath;

        /// <summary>Dedicated log directory (normally %LOCALAPPDATA%\BveResourceBridge\logs).</summary>
        public string LogDirectory;

        /// <summary>Bridge client file name inside PackageDir (renamed d3d9.dll).</summary>
        public string ClientFileName = "BveResourceBridge.x86.dll";

        /// <summary>x64 server, relative to PackageDir. The client searches .trex next to ITSELF (DLL-dir based), so this must sit beside the client.</summary>
        public string ServerRelativePath = Path.Combine(".trex", "NvRemixBridge.exe");

        /// <summary>Optional default config, relative to PackageDir.</summary>
        public string ConfRelativePath = Path.Combine(".trex", "bridge.conf");

        /// <summary>Runtime manifest inside PackageDir with SHA-256 entries and PairId.</summary>
        public string ManifestFileName = "package.txt";
    }

    public sealed class BridgeLoaderResult
    {
        public BridgeLoaderStatus Status;
        public string PackageDir;
        public string ClientPath;
        public string ServerPath;

        /// <summary>Non-zero only when Status == Loaded. NEVER FreeLibrary this.</summary>
        public IntPtr ClientHandle = IntPtr.Zero;

        /// <summary>True when DXVK_LOG_PATH/DXVK_CAPTURE_PATH were set process-locally.</summary>
        public bool LogPathRedirected;

        /// <summary>Human-readable evidence lines (paths, hashes, versions, Win32 errors).</summary>
        public List<string> Details = new List<string>();
    }

    public static class BridgeLoaderCore
    {
        private const int MaxLogPathLength = 240; // native side reads env with MAX_PATH (260) buffer

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr LoadLibraryW(string lpFileName);

        // Guards are ordered cheapest/safest first. Every branch logs through `log`.
        public static BridgeLoaderResult Run(BridgeLoaderOptions options, Action<string> log)
        {
            BridgeLoaderResult result = new BridgeLoaderResult();
            if (options == null) throw new ArgumentNullException("options");
            if (log == null) throw new ArgumentNullException("log");

            try
            {
                // ---- (0) Normally off: explicit enable config must exist. ----
                if (string.IsNullOrEmpty(options.ConfigFilePath) || !File.Exists(options.ConfigFilePath))
                {
                    result.Status = BridgeLoaderStatus.DisabledNoConfig;
                    result.Details.Add("normally-off: no config file at " + (options.ConfigFilePath ?? "<none>"));
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }

                string packageDir;
                string configPairId;
                if (!TryParseConfig(options.ConfigFilePath, out packageDir, out configPairId, result))
                {
                    result.Status = BridgeLoaderStatus.FailedConfigInvalid;
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }
                result.PackageDir = packageDir;

                // ---- (1) x86 process guard. ----
                if (IntPtr.Size != 4)
                {
                    result.Status = BridgeLoaderStatus.FailedNotX86;
                    result.Details.Add("process is " + (IntPtr.Size * 8) + "-bit; bridge client is x86");
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }

                // ---- (2) Target EXE guard. ----
                string actualExe = null;
                try
                {
                    using (Process self = Process.GetCurrentProcess())
                        actualExe = self.MainModule.ModuleName;
                }
                catch (Exception ex)
                {
                    result.Details.Add("MainModule lookup failed: " + ex.Message);
                }
                if (!string.Equals(actualExe, options.ExpectedExeModuleName, StringComparison.OrdinalIgnoreCase))
                {
                    result.Status = BridgeLoaderStatus.FailedWrongExe;
                    result.Details.Add("main module is '" + (actualExe ?? "<unresolved>") + "', expected '" + options.ExpectedExeModuleName + "'");
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }

                // ---- (3) BVE 5.x version guard. ----
                Version bve = options.ExpectedBveVersion;
                result.Details.Add("BveVersion=" + (bve == null ? "<null>" : bve.ToString()));
                if (bve == null || bve.Major != 5)
                {
                    result.Status = BridgeLoaderStatus.FailedWrongBveVersion;
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }

                // ---- (4) Process module scan: existing d3d9 / double load / existing proxy. ----
                List<string> loadedD3d9 = new List<string>();
                bool ourClientLoaded = false;
                try
                {
                    using (Process self = Process.GetCurrentProcess())
                    {
                        foreach (ProcessModule m in self.Modules)
                        {
                            string name = m.ModuleName;
                            if (string.Equals(name, "d3d9.dll", StringComparison.OrdinalIgnoreCase))
                                loadedD3d9.Add(m.FileName);
                            if (string.Equals(name, options.ClientFileName, StringComparison.OrdinalIgnoreCase))
                                ourClientLoaded = true;
                        }
                    }
                }
                catch (Exception ex)
                {
                    result.Status = BridgeLoaderStatus.FailedModuleScan;
                    result.Details.Add("module enumeration failed: " + ex.Message);
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }

                if (ourClientLoaded)
                {
                    result.Status = BridgeLoaderStatus.SkippedDoubleLoad;
                    result.Details.Add("module '" + options.ClientFileName + "' already loaded; refusing second load");
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }

                if (loadedD3d9.Count > 0)
                {
                    result.Status = BridgeLoaderStatus.SkippedD3d9AlreadyLoaded;
                    result.Details.Add("d3d9.dll already loaded: " + string.Join(", ", loadedD3d9.ToArray()));
                    foreach (string p in loadedD3d9)
                    {
                        if (!IsSystemD3d9Path(p))
                            result.Details.Add("WARNING: non-system d3d9.dll path suggests an existing proxy/virtualizer at " + p);
                    }
                    result.Details.Add("intervention skipped to avoid double-hooking or racing another D3D9 user");
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }

                // ---- (5) Pair completeness (client + server beside it). ----
                string clientPath = Path.GetFullPath(Path.Combine(packageDir, options.ClientFileName));
                string serverPath = Path.GetFullPath(Path.Combine(packageDir, options.ServerRelativePath));
                string confPath = Path.GetFullPath(Path.Combine(packageDir, options.ConfRelativePath));
                result.ClientPath = clientPath;
                result.ServerPath = serverPath;

                if (!File.Exists(clientPath) || !File.Exists(serverPath))
                {
                    result.Status = BridgeLoaderStatus.SkippedPairMissing;
                    if (!File.Exists(clientPath)) result.Details.Add("missing client: " + clientPath);
                    if (!File.Exists(serverPath)) result.Details.Add("missing server: " + serverPath);
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }
                if (!File.Exists(confPath))
                    result.Details.Add("note: no " + options.ConfRelativePath + " (bridge defaults apply)");

                // ---- (6) Runtime manifest: PairId identity + SHA-256 pair verification (no mixed pairs). ----
                string manifestPath = Path.GetFullPath(Path.Combine(packageDir, options.ManifestFileName));
                if (!File.Exists(manifestPath))
                {
                    result.Status = BridgeLoaderStatus.SkippedPairHashMismatch;
                    result.Details.Add("runtime manifest missing: " + manifestPath);
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }

                Dictionary<string, string> manifest = ParseKeyValueManifest(manifestPath, result);
                string manifestPairId;
                if (!manifest.TryGetValue("PairId", out manifestPairId) || string.IsNullOrEmpty(manifestPairId))
                {
                    result.Status = BridgeLoaderStatus.SkippedPairHashMismatch;
                    result.Details.Add("manifest has no PairId");
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }
                if (!string.Equals(manifestPairId, configPairId, StringComparison.OrdinalIgnoreCase))
                {
                    // Config must identify THIS package pair, not some other copy.
                    result.Status = BridgeLoaderStatus.FailedConfigInvalid;
                    result.Details.Add("config PairId '" + configPairId + "' != manifest PairId '" + manifestPairId + "'");
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }

                string expectedClientHash, expectedServerHash;
                if (!manifest.TryGetValue("Sha256Client", out expectedClientHash)
                    || !manifest.TryGetValue("Sha256Server", out expectedServerHash))
                {
                    result.Status = BridgeLoaderStatus.SkippedPairHashMismatch;
                    result.Details.Add("manifest lacks Sha256Client/Sha256Server");
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }

                string actualClientHash = Sha256File(clientPath);
                string actualServerHash = Sha256File(serverPath);
                result.Details.Add("client sha256=" + actualClientHash);
                result.Details.Add("server sha256=" + actualServerHash);
                result.Details.Add("pairid=" + manifestPairId);
                if (!string.Equals(actualClientHash, expectedClientHash, StringComparison.OrdinalIgnoreCase))
                {
                    result.Status = BridgeLoaderStatus.SkippedPairHashMismatch;
                    result.Details.Add("client hash mismatch (expected " + expectedClientHash + ") — refusing mixed/tampered pair");
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }
                if (!string.Equals(actualServerHash, expectedServerHash, StringComparison.OrdinalIgnoreCase))
                {
                    result.Status = BridgeLoaderStatus.SkippedPairHashMismatch;
                    result.Details.Add("server hash mismatch (expected " + expectedServerHash + ") — refusing mixed/tampered pair");
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }

                // ---- (7) Dedicated log target, process-local, BEFORE LoadLibraryW. ----
                // The native side reads DXVK_LOG_PATH via GetEnvironmentVariableA (ANSI) and
                // opens files with ANSI APIs → require ASCII-only, bounded length. The x64
                // server inherits this process environment (CreateProcess lpEnvironment=NULL).
                // If unusable: ABORT (never fall back to CWD rtx-remix, which may contain
                // existing files the test must not touch).
                if (string.IsNullOrEmpty(options.LogDirectory))
                {
                    result.Status = BridgeLoaderStatus.FailedLogPathUnusable;
                    result.Details.Add("LogDirectory not provided");
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }

                string logDirFull = Path.GetFullPath(options.LogDirectory);
                if (logDirFull.Length > MaxLogPathLength || !IsAscii(logDirFull))
                {
                    result.Status = BridgeLoaderStatus.FailedLogPathUnusable;
                    result.Details.Add("dedicated log path unusable (len=" + logDirFull.Length + " ascii=" + IsAscii(logDirFull) + "): " + logDirFull);
                    result.Details.Add("intervention aborted; CWD rtx-remix left untouched");
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }

                try
                {
                    Directory.CreateDirectory(logDirFull);
                }
                catch (Exception ex)
                {
                    result.Status = BridgeLoaderStatus.FailedLogPathUnusable;
                    result.Details.Add("cannot create log directory: " + ex.Message);
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }

                string existingLog = Environment.GetEnvironmentVariable("DXVK_LOG_PATH");
                string existingCapture = Environment.GetEnvironmentVariable("DXVK_CAPTURE_PATH");
                try
                {
                    Environment.SetEnvironmentVariable("DXVK_LOG_PATH", logDirFull, EnvironmentVariableTarget.Process);
                    Environment.SetEnvironmentVariable("DXVK_CAPTURE_PATH", logDirFull, EnvironmentVariableTarget.Process);
                }
                catch (Exception ex)
                {
                    result.Status = BridgeLoaderStatus.FailedLogPathUnusable;
                    result.Details.Add("cannot set process environment: " + ex.Message);
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }
                result.LogPathRedirected = true;
                result.Details.Add("DXVK_LOG_PATH=" + logDirFull + " (process-local; was '" + (existingLog ?? "<unset>") + "')");
                result.Details.Add("DXVK_CAPTURE_PATH=" + logDirFull + " (process-local; was '" + (existingCapture ?? "<unset>") + "')");
                result.Details.Add("x64 server inherits this environment (CreateProcess lpEnvironment=NULL) and reads the same variables");

                // ---- (8) Load the x86 client by ABSOLUTE path. Never FreeLibrary. ----
                IntPtr handle = LoadLibraryW(clientPath);
                if (handle == IntPtr.Zero)
                {
                    int err = Marshal.GetLastWin32Error();
                    result.Status = BridgeLoaderStatus.FailedLoadLibrary;
                    result.Details.Add("LoadLibraryW failed win32err=" + err + " path=" + clientPath);
                    log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                    return result;
                }

                result.ClientHandle = handle;
                result.Status = BridgeLoaderStatus.Loaded;
                result.Details.Add("LoadLibraryW ok handle=0x" + handle.ToInt64().ToString("X") + " path=" + clientPath);
                result.Details.Add("handle intentionally kept for process lifetime (no FreeLibrary; proxy objects point into the DLL)");
                result.Details.Add("x64 server will be launched from " + serverPath + " on first Direct3DCreate9");
                log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                return result;
            }
            catch (Exception ex)
            {
                // Never throw into the host (BveEX ctor path / test harness); record and abort.
                result.Status = BridgeLoaderStatus.FailedLoadLibrary;
                result.Details.Add("unexpected exception: " + ex);
                log("status=" + result.Status + " | " + string.Join(" | ", result.Details.ToArray()));
                return result;
            }
        }

        private static bool TryParseConfig(string configPath, out string packageDir, out string pairId, BridgeLoaderResult result)
        {
            packageDir = null;
            pairId = null;
            Dictionary<string, string> kv;
            try
            {
                kv = ParseKeyValueManifest(configPath, result);
            }
            catch (Exception ex)
            {
                result.Details.Add("config read failed: " + ex.Message);
                return false;
            }

            string dirValue;
            if (!kv.TryGetValue("PackageDir", out dirValue) || string.IsNullOrEmpty(dirValue))
            {
                result.Details.Add("config lacks PackageDir");
                return false;
            }
            if (!Path.IsPathRooted(dirValue))
            {
                result.Details.Add("config PackageDir must be an absolute path: " + dirValue);
                return false;
            }
            if (!Directory.Exists(dirValue))
            {
                result.Details.Add("config PackageDir does not exist: " + dirValue);
                return false;
            }
            packageDir = Path.GetFullPath(dirValue);

            string pairValue;
            if (!kv.TryGetValue("PairId", out pairValue) || string.IsNullOrEmpty(pairValue))
            {
                result.Details.Add("config lacks PairId (config must identify the actual package pair)");
                return false;
            }
            pairId = pairValue;
            result.Details.Add("config PackageDir=" + packageDir);
            return true;
        }

        // Simple "Key=Value" line format, '#' comments, case-insensitive keys.
        // Used for both config.txt and the runtime package.txt manifest.
        private static Dictionary<string, string> ParseKeyValueManifest(string path, BridgeLoaderResult result)
        {
            Dictionary<string, string> kv = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (string rawLine in File.ReadAllLines(path))
            {
                string line = rawLine.Trim();
                if (line.Length == 0 || line.StartsWith("#")) continue;
                int eq = line.IndexOf('=');
                if (eq <= 0) continue;
                string key = line.Substring(0, eq).Trim();
                string value = line.Substring(eq + 1).Trim();
                if (key.Length > 0) kv[key] = value;
                else result.Details.Add("manifest line ignored (no key): " + line);
            }
            return kv;
        }

        private static string Sha256File(string path)
        {
            using (SHA256Managed sha = new SHA256Managed())
            using (FileStream stream = File.OpenRead(path))
            {
                byte[] hash = sha.ComputeHash(stream);
                StringBuilder sb = new StringBuilder(hash.Length * 2);
                for (int i = 0; i < hash.Length; i++)
                    sb.Append(hash[i].ToString("X2"));
                return sb.ToString();
            }
        }

        private static bool IsAscii(string s)
        {
            foreach (char c in s)
                if (c > 127) return false;
            return true;
        }

        private static bool IsSystemD3d9Path(string path)
        {
            string winDir = Environment.GetEnvironmentVariable("WinDir");
            if (string.IsNullOrEmpty(winDir)) return true; // cannot judge → treat as system, only note path
            string systemDir = Path.Combine(winDir, "System32");
            string syswowDir = Path.Combine(winDir, "SysWOW64");
            string full;
            try { full = Path.GetFullPath(path); }
            catch { return false; }
            return full.StartsWith(systemDir, StringComparison.OrdinalIgnoreCase)
                || full.StartsWith(syswowDir, StringComparison.OrdinalIgnoreCase);
        }
    }
}