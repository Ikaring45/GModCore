# GLua Gameplay Bootstrap M1 corpus harness

This directory turns the three reports under `Docs/GLuaAnalysis/` into an
automated source-fidelity gate without redistributing Garry's Mod Lua files.
The harness reads a local install and writes only paths, SHA-256 hashes,
classifications, and diagnostics to its report. The default runner starts paired, strict SERVER and
CLIENT runtimes for Sandbox and Trouble in Terrorist Town (TTT).

## How the load gate works

Each selected target starts once through `--gmod-corpus <root> <target> <report.json>`.
A successful file return is recorded after loadFile, include or an uncached
Lua require. A directory listing, file read, compiled chunk, module cache hit
or AddCSLuaFile announcement cannot satisfy the gate. The M1 realm rules
require 124 files on both sides, 100 on CLIENT only and 35 on SERVER only.
Missing or unexpected execution on either side fails that file.

The runtime loads scripted weapons, entities and client effects in their
class environments. For a projected path, the trace checks the mounted bytes
against the source before crediting a gamemode file. TTT also checks its
class registries and language table. Sandbox explicitly exercises the ten
nested sensorbone registration files as a separate diagnostic after startup.
This leaves normal autorun directory traversal unchanged.

The schema 2 JSON report stores target timings, per-target trace filenames,
and required and observed realms per file. Registration failure, missing
trace data and process errors fail the load gate. A separate compile-only
check can still verify syntax when execution did not reach a file.
The Workshop and visual tests are separate from this core corpus.

## What is tested now

- Priority bootstrap: `includes/init.lua` and the five core modules.
- Priority extensions: string, table, math, file, net, entity, and player.
- Base Gamemode: 19 files.
- `lua/autorun`: 34 files.
- Sandbox and Spawnmenu: 50 files plus the global `drive_sandbox.lua`
  fallback source.
- TTT T0 corpus: 142 files.
- Gameplay aggregate: 246 files; complete priority aggregate: 259 files.

Diagnostic classification is deliberately conservative. Lexer/parser and
decode errors are exact. Missing-API and VFS categories are heuristic until
the runtime exposes structured errors. Any diagnostic that does not match an
explicit rule remains `UNCLASSIFIED-RUNTIME` instead of being guessed into a
PASS category.

## Windows usage

From the package directory:

```powershell
./Tests/GModCorpus/run_m1_corpus.ps1 -SelfTest

./Tests/GModCorpus/run_m1_corpus.ps1 `
  -GModRoot "C:\Program Files (x86)\Steam\steamapps\common\GarrysMod\garrysmod" `
  -Gate parse
```

If Swift was installed after the current terminal/app process started, refresh
the process environment before running the commands:

```powershell
$machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
$env:Path = "$machinePath;$userPath"
$env:SDKROOT = [Environment]::GetEnvironmentVariable('SDKROOT', 'User')
```

An executable that terminates without any diagnostic (for example because a
Swift runtime DLL is absent from `PATH`) is classified as `[FAIL][HARNESS]`;
it is never counted as a Lua parser result.

`-Gate parse` is the default syntax gate. Use `-Gate load` to require all
files to finish in the intended execution contexts.

```powershell
./Tests/GModCorpus/run_m1_corpus.ps1 `
  -GModRoot "C:\Program Files (x86)\Steam\steamapps\common\GarrysMod\garrysmod" `
  -Gate load
```

Useful options:

- `-Cohort bootstrap-modules,priority-extensions` runs selected cohorts.
- `-RuntimeMode gmod` is the default production gate. It uses the strict GMod
  bootstrap and never supplies placeholder engine objects.
- `-RuntimeMode gmod-isolated` preserves the original per-file strict SERVER
  diagnostic for comparison before game initialization.
- `-RuntimeMode gmod-discovery` enables explicitly diagnostic scaffolds. A
  source that touches any scaffold is recorded as `[SKIP][DISCOVERY]` with
  `loadPassed=false`, even if it reaches the end of the file.
- `-RuntimeMode standalone` uses the bare `--file` runner for parser-only
  comparisons without realm/VFS bootstrap state.
- `-ConformanceExecutable <path>` uses an already-built runner.
- `-NoBuild` skips `swift build` when an explicit/existing runner is used.
- `-ReportDirectory <path>` selects the JSON/Markdown output directory.
- `-AllowCorpusDrift` reports changed file counts without failing the gate.
- `-TimeoutSeconds <n>` limits each target session or individual file process.

By default reports go to the system temporary directory, keeping generated
GMod fingerprints and local paths out of Git.

## Corpus harness and SwiftPM tests

Copyright-safe unit fixtures, including Source KeyValues V1 and the GLua type
and bit surfaces, live in `GModEngineTests` and run with:

```powershell
swift test
```

The GMod corpus remains a separate script because its source files come from a
user-owned local installation and must not become SwiftPM resources. It reuses
the supported diagnostic product:

```powershell
swift build --product GModLuaConformance
```

On Windows, the package manifest excludes `GModApp` and `GModMetal`, where
SwiftUI and Metal are unavailable, while retaining `GModLua`, `GModEngine`,
the conformance executable, and `GModEngineTests`.

## Deferred gates are not passes

Every report explicitly emits:

- `[SKIP][BEHAVIOR]` for gameplay scenarios beyond startup and registration.
- `[SKIP][RENDER]` for headless VGUI/render snapshots.
- `[SKIP][WORKSHOP]` for Workshop/GMA/mounted-addon behavior.

The declarative M1 contract in `manifest.json` records the expected registry
counts (network strings, cleanup categories, Spawnmenu registrations, and TTT
net entries) for later load/lifecycle runners. These values are not marked as
verified by a successful file return.
