---
name: pwsh-coding
description: Use when writing PowerShell code or Pester tests. Covers gotchas and common patterns.
---

# Cryptographically secure random bytes

`Get-Random` is seeded from the clock — not cryptographically secure. For keys, tokens, or any
secret material, use `RandomNumberGenerator`:

```powershell
$bytes = [byte[]]::new(32)
[System.Security.Cryptography.RandomNumberGenerator]::Fill($bytes)
$key = [System.Convert]::ToBase64String($bytes)
```

# `[Parameter()]` activates advanced mode — `$ARGS` goes empty

Adding any `[Parameter()]` attribute to a `param()` block activates advanced function mode, even
without `[CmdletBinding()]`. In advanced mode `$ARGS` is always empty — extra positional arguments
are rejected with "A positional parameter cannot be found that accepts argument '...'".

For scripts that use `$ARGS` to forward pass-through args, use plain typed params with no
`[Parameter()]` decoration:

```powershell
# Correct — $ARGS captures remaining args
param([string] $Harness, [scriptblock] $LaunchHook)

# Broken — advanced mode, $ARGS always empty
param([Parameter(Mandatory)] [string] $Harness, [Parameter(Mandatory)] [scriptblock] $LaunchHook)
```

If mandatory enforcement is needed in advanced mode, capture remaining args explicitly:
`[Parameter(ValueFromRemainingArguments)] $PassThrough`.

The flip side: a non-advanced script silently absorbs *unknown named* arguments into `$ARGS` instead
of failing. So common parameters look accepted and do nothing — `-WarningVariable w` leaves `$w`
`$null`, `-ErrorAction Stop` is ignored. Add `[CmdletBinding()]` to any script whose caller (or test)
relies on a common parameter.

# `[Parameter(Mandatory)] [string]` rejects the empty string

Mandatory means "not `$null` *and* not empty", so a parameter carrying data from outside — stdin, a
file, a caller's argument — fails binding on input that is merely empty rather than missing, and in a
non-interactive host that is a hard error rather than a prompt. If empty is a legal value, say so:

```powershell
[Parameter(Mandatory)] [AllowEmptyString()] [string] $ScriptText
```

The same applies to `[AllowEmptyCollection()]` for arrays. Worth checking whenever a refactor moves
inline code into a function: the inline version happily handled `''`, and the extracted one won't.

# Calling a script for its return value

Use `& $file` not `. $file`. Dot-source runs the script in the current scope and imports its
definitions — only use it when you need that (e.g. loading helper functions). For a script that
returns data, `& $file` is correct.

# Guarding a script's entrypoint so it can be dot-sourced

Any top-level script that calls its own logic unconditionally at the bottom — e.g. a `main` function,
following the "define `main` at the top, invoke it from the bottom" literate-structure convention —
can't be dot-sourced without triggering that call, whether to unit-test its helper functions or to
import them for reuse elsewhere. Guard the call:

```powershell
param(...)           # must stay at top — NOT inside the if block

function Helper { ... }

if ($MyInvocation.InvocationName -ne '.') {
    # main body — only runs when executed directly, not when dot-sourced
}
```

`$MyInvocation.InvocationName` is `.` when the script is dot-sourced, and the script's own name/path
otherwise — normal execution (`& script.ps1`, or running it directly) is unaffected.

Test files dot-source the script (`BeforeAll { . "$PSScriptRoot/myscript.ps1" }`) to load helpers
without triggering the body. Don't create separate files just to hold helpers for a single script.

# Accumulating into an array

Start with `$x = @()` and use `$x +=` to add elements. Do not use `[array]$source` when `$source`
might come from an `if`/`else` expression — PowerShell's pipeline can collapse an empty `@()` to
`$null`, so `[array]$null` gives `@($null)` (one null element) instead of an empty array.

# Consuming an array from a function call or property chain

A function returning a single-element array collapses to the bare element when the caller captures
it: `function Test-Ret { return @(@{a=1}) }; $r = Test-Ret` gives `$r` as a `Hashtable`, not an
array.

Chaining `@(FunctionCall).property` compounds this: it goes through array member-enumeration
(since `@(FunctionCall)` is an array), not ordinary property access, which collapses the
property's own value the same way — a single-element value collapses to a bare scalar, and an
*empty* value collapses to `$null` (then `@($null)` is a 1-element array containing `$null`, not
an empty array — see "Accumulating into an array" above).

Fix: assign to a variable first, then access properties normally — plain scalar property access,
immune to member-enumeration collapse:

```powershell
# Broken - collapses on both a single-element AND an empty .read
function getAgentRoPaths() {
    return @(Get-PratAgentGrantedPaths).read + @(Get-AgentRoPaths)
}

# Correct
function getAgentRoPaths() {
    $granted = Get-PratAgentGrantedPaths
    return @($granted.read) + @(Get-AgentRoPaths)
}
```

The empty case surfaces downstream as `Cannot bind argument to parameter 'Path' because it is an
empty string`, wherever the resulting array gets passed to something that binds each element as a
path.

A related but separate trap: `ConvertTo-Json $arr -AsArray` where `$arr` is passed positionally
(not piped). `-AsArray` wraps whatever's bound to `-InputObject` in an *additional* array layer —
correct for a scalar (the pipeline single-item-collapse case `-AsArray` is meant to fix), but wrong
once `$arr` is already a genuine array: `ConvertTo-Json @(1,2) -Depth 5 -AsArray` produces
`[[1,2]]`, not `[1,2]`. If `$arr` is already a real array (built via `@()`/`+=`, not piped in), omit
`-AsArray`.

**The mirror-image trap**: a function that force-returns an array via the leading-comma idiom
(`return ,@(...)`, to stop a single/zero-element array from collapsing per above) breaks if the
*caller* also wraps the call in `@(...)`. The function already emits the array as one pipeline
object; the caller's `@()` then collects that single object into an *outer* 1-element array,
silently nesting it. E.g. `function getModelArgs { ...; return ,@() }` — calling
`@(getModelArgs $null)` yields `@(@())` (Count 1, containing an empty array), not the intended
empty array; `Should -HaveCount 0` fails while printing identically to the correct case. Fix:
assign directly (`$r = getModelArgs $null`) and work from `$r`/`$r.Count` — never wrap a
comma-forced call in `@()`.

# `@{}` hashtable keys are case-insensitive by default

A plain `@{}` (`System.Collections.Hashtable`) uses a case-insensitive string comparer: `$h=@{};
$h['foo']='x'; $h['Foo']` returns `'x'`, and `ContainsKey` matches the same way. Relying on
this for an id lookup across differently-cased keys needs no extra normalization — but it only
holds for plain `@{}` tables, not `[ordered]@{}` or an explicitly-constructed .NET dictionary with
a case-sensitive comparer.

# Variable names are case-insensitive too — a loop local can silently destroy a parameter

`$parentId` and `$ParentId` are the same variable, so a loop body that assigns to a differently-cased
spelling of one of the function's own parameters overwrites the caller's argument:

```powershell
function Get-Descendants([int] $ParentId) {
    foreach ($p in Get-Process) {
        $parentId = $null           # this IS $ParentId
        try { $parentId = $p.Parent.Id } catch {}
        ...
    }
    walkFrom $ParentId              # the last process's parent, not what the caller passed
}
```

Compounding trap: a `param()` type constraint persists on the variable, so `$parentId = $null` on an
`[int]` parameter stores `0`, not `$null` — which also makes a later `if ($null -ne $parentId)` guard
dead. Both failures are silent. Give loop locals distinct names, and don't null-guard a variable
carrying a value-type constraint.

Dot-sourcing a script in a Pester `BeforeAll` also binds its `param()` names (e.g. `$PipelineProfile`)
in that scope, shadowing a test variable of the same name in any casing; give test variables distinct names.

Pester 5's `Invoke-InNewScriptScope` dot-sources a wrapper with `$private:p` and `$private:d` in the
caller's session state, overwriting caller variables with those names; ordinary module-local
variables do not. Avoid `$p` and `$d` across `Invoke-Pester`, and resolve file targets to absolute
paths before the call.

# In `"..."`, a variable name runs on through letters, digits, `_`, `?` and `:`

`"$name_old"`, `"?$name?"`, `"$foo:bar"` expand to nothing. Write `${name}`; for `.Prop` or `[i]`, write
`$($foo.Prop)`.

# `ConvertTo-Json` on a `[hashtable]` emits keys in per-process-random order

When serializing to a generated file that's later compared as text (e.g. `Install-TextToFile`) or
committed, build the object with `[ordered]@{}`, not `@{}`. .NET randomizes `String.GetHashCode`
per-process, so a plain `[hashtable]`'s enumeration order — and thus `ConvertTo-Json`'s key order —
varies from run to run; identical data then serializes to different text, and a text-diff comparison
sees a spurious change every time (this made an installer stage report "updating" on every deploy).
`[ordered]` (OrderedDictionary) preserves insertion order, so the output is deterministic.

# `ConvertFrom-Json` auto-parses ISO-8601 strings into `[datetime]`

`ConvertFrom-Json` (pwsh 7.6) turns a string value that looks like an ISO-8601 timestamp into a
`[datetime]`, not a string:

```powershell
'{"timestamp":"2026-11-29T03:14:31Z"}' | ConvertFrom-Json | ForEach-Object { $_.timestamp.GetType().Name }
# DateTime
```

So a test that reads a JSONL record back and asserts on a timestamp field is not asserting on the
text you wrote — it's asserting on a `[datetime]` that `Should -Match` stringifies via `ToString('O')`
(`2026-11-29T03:14:31.0000000Z`), which won't match the `...Z` pattern you'd expect from the file.
The file is right; the test is fighting the auto-parse. Assert on the raw line instead — that's what a
cross-machine reader sees:

```powershell
$raw = (@(Get-Content $file))[0]
$raw | Should -Match '"timestamp":"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z"'
```

The same auto-parse makes `Should -BeOfType 'int'` fail on a JSON integer (it comes back `[long]`);
assert the value, not the type.

# Inspecting rich objects — select fields, don't serialize the whole thing

Objects built by tooling often carry live machinery that inspection renders badly: a member holding
a scriptblock makes `ConvertTo-Json` emit the scriptblock's entire AST (kilobytes of noise per
scriptblock — e.g. a `Get-PratProject` descriptor), and `Format-Table`/`Format-List` output needs a
console width, so it can come back blank in non-interactive sessions (pipe through
`Out-String -Width <N>`). To inspect, name the fields you want — `$p.id`, or
`$p | Select-Object id, root, parentId` — and reserve whole-object serialization for objects you
built yourself from plain data.

# Two differently-shaped result sets: the second one prints as blank rows

The formatter picks the output table's columns from the **first** object it renders and reuses them
for everything that follows, so a later object with different properties prints as an empty row — no
error, no warning, and nothing in the exit code:

```powershell
[pscustomobject]@{X=1}; [pscustomobject]@{Y=2}
# X
# -
# 1
#            <- the second object; its data is simply gone
```

Both sets have to be rendered by the *auto-generated* table for this to bite — `[pscustomobject]`,
`Select-Object` output, anything with no registered format view. Measured:

<!-- prettier-ignore -->
| Case | Result |
|---|---|
| `A` then `B` (different property sets) | `B` blank |
| `A; B; A` | first and third render; the shape is locked for the whole stream, not just the next object |
| `gci \| Select Name` then `gps \| Select Id` | second set blank, even though the typenames differ |
| `@{X=1}` then `@{X=2;Y=3}` | renders, but the extra `Y` column is silently dropped |
| strings or numbers interleaved with objects | fine — scalars don't lock the shape |
| `Get-Item` then `[pscustomobject]` | fine — an object with a registered view does switch (to list) |

It costs most when the output is read by something that can't re-run the script — a log, a
transcript, a calling program — because a blank row is indistinguishable from a legitimately empty
value. Ways out, in preference order:

- Don't depend on the rendering: assert on values (`$result.Y`), not on printed rows.
- Give the sets one shape (`Select-Object` the same properties), or emit one shape per script.
- Format each set explicitly — `$setA | Format-Table; $setB | Format-Table` — which starts a fresh
  table per set and renders both correctly, at a console and through `Out-String -Stream` alike.

# `Write-Host` labels jump ahead of the pipeline output they label

`Write-Host` writes straight to the host; pipeline objects go through the formatter, which buffers
while it waits to see whether more objects of the same shape follow. Labelling result sets with
`Write-Host` therefore reorders the output — every label prints first, then one merged table:

```powershell
Write-Host "=== first ==="; [pscustomobject]@{ A = 1 }
Write-Host "=== second ==="; [pscustomobject]@{ A = 2 }
# === first ===
# === second ===
# A
# -
# 1
# 2
```

Measured on pwsh 7.6.6. It reads as "the first command returned nothing and the second returned two
rows" — a wrong conclusion about the command rather than about the rendering, which is expensive
when the command is a query you are about to act on.

Ways out: put the label in the data (`Select-Object @{n='Source';e={$name}}, ...`), or render each
set yourself with `| Format-Table | Out-String | Write-Host`, which also fixes the shape-locking
above.

# Parameter forwarding in wrapper functions

When writing a thin wrapper function that forwards all arguments to a script or another function,
use `param()` + `@PSBoundParameters` — **not** bare `@args`:

```powershell
# Correct
function Invoke-Something {
    param([switch]$NoCoverage, $PathToTest, $RepoRoot, [switch]$PassThru)
    & "$PSScriptRoot/Invoke-Something.ps1" @PSBoundParameters
}

# Broken — @args splits -Switch:$false into a flag and a positional 'False'
function Invoke-Something { & "$PSScriptRoot/Invoke-Something.ps1" @args }
```

**Why `@args` breaks:** callers often use `:$value` syntax for switches (e.g.
`-NoCoverage:$CommandParameters['NoCoverage']`). PowerShell splits `-NoCoverage:$false` into the
flag `-NoCoverage:` and a separate positional argument `False`. The called script then errors:
"A positional parameter cannot be found that accepts argument 'False'."

`@PSBoundParameters` forwards named parameters correctly, including switches with explicit values.

**An `@array` splat binds positionally**, so it can't carry a named parameter at all: a
`-Name`-looking element is just a string value to the callee. A script holding passthrough args in an
array — typically a `[Parameter(ValueFromRemainingArguments = $true)]` catch-all — therefore has to
declare any parameter it means to forward and pass it by name (`-CommitBranch $CommitBranch`).
A `-Name:value` token arriving in such a catch-all is also split into two elements (`-Name:` and
`value`), so re-splatting loses the pairing even when the callee does declare the parameter.

**Splatting a single string** (`@f`) passes each character as an argument. Make it an array first: `$f = @($f)`.

**Adding a parameter to a script whose contract is "extra positional args land in `$ARGS`"** makes
that parameter capture the first positional argument — a caller's prompt string, say — from every
caller that doesn't bind it, silently. `[CmdletBinding(PositionalBinding = $false)]` plus an explicit
`[Parameter(ValueFromRemainingArguments = $true)] [string[]] $PassThroughArgs` removes the ambiguity;
`$ARGS` is unavailable in advanced mode anyway (see above), and the catch-all replaces it.

# Feeding a multi-line script to an external interpreter

There is no heredoc. `python - <<'PY'` parses as a redirection pwsh doesn't have, and the error names
`&` in a pipeline rather than the heredoc, so it's easy to misread. Use a single-quoted here-string and
a temp file:

```pwsh
$src = @'
print("no $interpolation in a single-quoted here-string")
'@
Set-Content -Path $tmp -Value $src -Encoding utf8
python $tmp
```

The closing `'@` must start at column 0. `python -c "..."` works for one-liners, but pwsh's own quoting
rules apply to the string first, so anything with nested quotes is better off in a file.

# `@{` inside an argument to a native command is parsed by pwsh first

pwsh reads `@{` as the start of a hashtable literal wherever it appears in a bare argument, so a git
revision expression carrying one never reaches git:

```powershell
git rev-list --count main..main@{upstream}
# git.exe: ScriptBlock should only be specified as a value of the Command parameter.
git rev-list --count 'main..main@{upstream}'   # correct
```

Measured on pwsh 7.6.6. The error is attributed to the native command and names ScriptBlock and
Command — neither of which appears in the line — so it doesn't point at the token that caused it.
Quote any argument containing `@{...}`: `@{upstream}`, `@{u}`, `@{2.days.ago}`, `HEAD@{1}`.

# `Select-Object -First N` on a native command kills it mid-work

`-First` stops the upstream pipeline as soon as it has N items. Upstream is a process, so stopping it
means terminating that process wherever it happens to be. For reading the output of a command that
has already done its work, that is harmless. For a command still doing the work — `git merge`,
`git checkout`, an installer, a long copy — it interrupts the operation partway and leaves whatever
half-finished state that implies:

```powershell
git merge --ff-only v2 2>&1 | Select-Object -First 8    # git dies during "Updating files: 56%"
```

That left a repo with its branch and index still on the old commit, 622 untracked files and a stale
`.git/index.lock`.

`$LASTEXITCODE` is left **empty**, not non-zero, so nothing in the exit code says the command was cut
short. Combined with truncated output, the run reads as a success.

Capture first, then slice — `$out` holds everything, and the command runs to completion:

```powershell
$out = git merge --ff-only v2 2>&1
$out | Select-Object -First 8
```

Better still for a noisy command, ask it for less: `--quiet`, `--no-progress`, `-q`.

How far the command gets before dying isn't bounded by N — output is buffered, so the process runs on
a little past the item that satisfied the sink. `-First 3` let 3 of 20 lines through; `-Index 0,2` let
9. Don't reason about the damage from N.

Measured on pwsh 7.6.6, against a child emitting 20 lines over ~1280 ms:

<!-- prettier-ignore -->
| Sink | Child got to | Elapsed |
|---|---|---|
| none (control) | 20/20 lines | 1217 ms |
| `Select-Object -First 3` | 3/20 | 325 ms |
| `Select-Object -Index 0,2` | 9/20 | 306 ms |
| `Select-String -List 'line'` | 20/20 | 1243 ms — does *not* stop upstream |
| `ForEach-Object { ...; break }` | 0/20 | see below |

`break` is the worst of them: the native command reports `Program 'pwsh.exe' failed to run: System
error`, which reads as a problem with the child rather than with the sink, and a `break` with no
enclosing loop also abandons the rest of the script, so the lines after the pipeline never run.

# Inconsistent ~ handling
Unlike `$home`, Powershell doesn't expand `~` before passing it to things that don't understand it - like external
programs or .NET APIs. So we have to be carefuly to expand it ourselves, in such cases.
Another somewhat surprising case is `pwsh -File ~/...` - that too doesn't expand `~`.

# .NET APIs resolve relative paths against the process working directory

`Set-Location`/`cd` moves PowerShell's own location, not `[Environment]::CurrentDirectory`, so
`[IO.File]::ReadAllBytes('lib/foo.ps1')` after `cd ~/myrepo` still resolves against wherever the
process started. Pass .NET APIs an absolute path.

# Checking whether a path is absolute

Call `Expand-TildePath $path` before `[System.IO.Path]::IsPathRooted` — .NET doesn't understand
PowerShell's `~`, so `IsPathRooted("~/prat")` returns `$false`. `Expand-TildePath` (in PratBase)
uses `GetUnresolvedProviderPathFromPSPath` and works on paths that don't exist yet.

```powershell
if ($Path) { $Path = Expand-TildePath $Path }
if ([System.IO.Path]::IsPathRooted($Path)) { ... }
```

# Scriptblocks passed as hooks — variable capture and shadowing

A plain `{ }` scriptblock captures a live reference to its defining scope's SessionStateInternal.
Variables from the defining scope are accessible when the hook runs. The risk is **shadowing**: a
variable anywhere in the call chain between invoker and hook that shares a name takes precedence.
Pester `Mock` bodies behave the same: a mock reading a test's `$records` gets `$null` once the production
function calling the mocked command has a local `$records`.

**`.GetNewClosure()`** — snapshots variable values at definition time, making them immune to
shadowing. Safe when the scriptblock stays in-process and is never serialized:

```powershell
$claudeExe = "$home\.local\bin\claude.exe"
$hook = { & $claudeExe @allArgs }.GetNewClosure()   # $claudeExe value embedded, not looked up
```

**`[scriptblock]::Create()`** — bakes values into source text via string interpolation. Required
when the scriptblock goes through `Strip-Scriptblocks` / `Import-Scriptblock` (which reconstruct
from source text, discarding any `.GetNewClosure()` captures):

```powershell
$claudeExe = "$home\.local\bin\claude.exe"
$hook = [scriptblock]::Create("& '$claudeExe' @allArgs")   # value is in the source text
```

Switch params (`[switch] $NoSandbox`) are captured correctly by `.GetNewClosure()` as bool values.

**Functions are not captured** — only variables are. A function defined in the outer scope and
called by name inside the hook will fail after `.GetNewClosure()`. Workaround: store the function
as a variable using `${function:name}` syntax before closing over it:

```powershell
function getToken { ... }
$getToken = ${function:getToken}   # captured as a variable by GetNewClosure()

$hook = {
    $tok = & $getToken             # call via variable, not by name
}.GetNewClosure()
```

# Keep scriptblocks thin — extract implementation into functions

Closures capture the entire outer scope, so any variable name collision between the outer scope
and the scriptblock body is a latent bug. Keep the scriptblock as a thin wiring layer and put the
implementation in a named function, making dependencies explicit via parameters:

```powershell
function Invoke-MyHook($param1, $capturedVal, $resumeSid, $allArgs) {
    # all logic here — dependencies are explicit parameters
}

$capturedVal  = "..."
$invokeMyHook = ${function:Invoke-MyHook}
$hook = {
    param($resumeSid, $allArgs)
    & $invokeMyHook $param1 $capturedVal $resumeSid $allArgs
}.GetNewClosure()
```

The scriptblock becomes a legible declaration of what flows in. The function is independently
testable without any closure setup.

# Error-handling traps in pipeline redirection

`throw` is a terminating error — it bypasses `2>&1 | ForEach-Object` pipeline redirection entirely.
Wrap the pipeline in `try/catch` to handle both terminating and non-terminating errors:

```powershell
try {
    & $inner 2>&1 | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) { "[err] $($_.Exception.Message)" }
        else { $_ }
    }
} catch {
    "[err] $_"
    exit 1
}
```

# `exit N` inside a scriptblock exits the process

`exit N` inside `& { ... }` exits the **containing process**, not just the scriptblock.
To propagate an exit code without exiting, check `$LASTEXITCODE` after the block, or use a child
process (`pwsh -c ...`).

# Scriptblocks assigned as .NET delegates need a runspace — don't use for off-thread callbacks

A scriptblock assigned directly to a delegate-typed property (e.g. `HttpClientHandler`'s
`ServerCertificateCustomValidationCallback`, `SslStream`'s `RemoteCertificateValidationCallback`)
needs a PowerShell runspace to execute. If .NET invokes it on a thread that doesn't have one
available — the normal case for TLS handshake callbacks, which run on background/IO threads — it
either hangs indefinitely (if the calling thread is itself blocked synchronously via
`.GetAwaiter().GetResult()`, since that thread can't service the callback either) or throws
`PSInvalidOperationException: There is no Runspace available to run scripts in this thread`.
Confirmed by direct repro: a scriptblock that just returns `$true` never even logged that it ran.

Fix: compile the logic as C# via `Add-Type` and assign a method group (`$instance.MethodName`) to
the delegate property instead — compiled code has no runspace dependency:

```powershell
if (-not ('MyValidator' -as [type])) {
    Add-Type -TypeDefinition @'
public class MyValidator {
    public bool Validate(...) { ... }
}
'@
}
$validator = [MyValidator]::new(...)
$handler.ServerCertificateCustomValidationCallback = $validator.Validate
```

# `Add-Type` treats some obsolete .NET APIs as hard errors, not warnings

Compiling `new X509Certificate2(byte[])` (or the file-path / byte[]+password overloads) inside
`Add-Type -TypeDefinition` fails with `error SYSLIB0057: ... is obsolete` — a compile error, not a
warning, unlike calling the same obsolete constructor from plain PowerShell (silently allowed there).
Use `[X509CertificateLoader]::LoadCertificate(bytes)` / `LoadPkcs12FromFile(path, password)` instead
inside `Add-Type` blocks.

# `Add-Type -TypeDefinition` compiles on every process start

It costs 100–300 ms per process. On a path a user waits on, use PratBase's `Import-CompiledType`, which compiles once
into a cached dll and loads it in ~3 ms.

# Windows SChannel rejects PEM-loaded cert+key pairs as TLS server certs ("ephemeral keys")

`X509Certificate2.CreateFromPemFile(certPath, keyPath)` loads correctly (readable, `HasPrivateKey`
true), but its key is "ephemeral" — not backed by a persisted CAPI/CNG key container. Using that
cert as the server certificate in `SslStream.AuthenticateAsServer(...)` on Windows fails with
`AuthenticationException: Authentication failed because the platform does not support ephemeral
keys` (inner: `Win32Exception: No credentials are available in the security package`). Windows/
SChannel-specific — doesn't affect Linux/macOS, and doesn't affect real servers using their own TLS
stack (e.g. llama-server's OpenSSL). Re-exporting through a PFX
(`X509CertificateLoader.LoadPkcs12FromFile`, or `new X509Certificate2(cert.Export(Pfx))`) did not
reliably resolve it under a sandboxed/restricted account either (`Access denied` / "credentials ...
not recognized"). If a test needs a real TLS server and the project already has one with its own TLS
stack, drive that instead of standing up an `SslStream` server from a PEM cert.

# ProcessStartInfo UTF8 encoding writes a BOM that breaks a child pwsh's parser

Setting `StandardInputEncoding`/`StandardOutputEncoding` on a `System.Diagnostics.ProcessStartInfo`
to `[System.Text.Encoding]::UTF8` writes a BOM preamble onto the stream. If the child process reads
that stdin with `[scriptblock]::Create($text)` (or otherwise parses it as PowerShell source), the
BOM becomes part of the first token, breaking parsing: `The term '<BOM>[pscustomobject]@' is not
recognized as a name of a cmdlet...`. Use `[System.Text.UTF8Encoding]::new($false)` (BOM-less)
instead for both properties.

# `StandardOutput.ReadToEnd()` is unbounded, and a grandchild can pin the pipe open forever

`ReadToEnd()` returns at EOF, and EOF arrives only once **every** process holding the write end of
that pipe has closed it. A child started with `UseShellExecute = $false` and no redirection of its
own inherits the parent's handles, so a wedged grandchild keeps the pipe open after you kill the
child — `WaitForExit(ms)` and `Kill()` don't help, because neither closes a handle another process
holds. A `WaitForExit(ms)` placed *after* a `ReadToEnd()` is therefore not a bound at all; it is
unreachable in exactly the case it was written for.

For a process whose descendants may outlive it, don't hand it a pipe. Redirect to files and poll:

```powershell
$p = Start-Process -FilePath pwsh -ArgumentList ... -PassThru `
     -RedirectStandardOutput $outFile -RedirectStandardError $errFile
if (-not $p.WaitForExit(20000)) { $p.Kill() }
$stdout = Get-Content $outFile -Raw
```

`Start-Process -RedirectStandardInput` takes a file path too, so stdin-fed children are covered the
same way. File handles can't deadlock the reader.

# Pester: shadowing module functions for standalone scripts

A command only becomes mockable once something has made it exist as a PowerShell **function** in
scope — a cmdlet or a real module-exported function already qualifies, but a name that only
resolves via `$env:Path` as an `.ps1` file (e.g. a `pathbin` script invoked by bare name, not `&
path`) does not. For that case, pre-declare an empty shadow function of the same name before
`Mock`ing it:

```powershell
Context "subproject path inference" {
    BeforeAll {
        function Get-PratProject { param($Location) @{ id = 'myproject'; parentId = 'parent' } }
        # ...setup fixtures...
    }
    It "..." { $result = & $script -FilePath $path; ... }
}
```

PowerShell's scope chain makes the locally-defined function visible inside `& $script` calls, and it
shadows the module-exported function of the same name. Confirmed empirically in Pester v5 — a function
defined in `Context BeforeAll` shadows the module export for `It` blocks within that context. This
also works when the *production* code under test defines its own same-named function internally
(e.g. a mock-seam helper) — the test's shadow, defined first, still wins.

Skipping the shadow fails **silently**: `Mock Get-Foo` on a PATH-resolved `.ps1` is accepted with no
error and the real script still runs, which reads exactly like a mock returning real-looking data.
Check `(Get-Command X).CommandType` when a mock appears to be ignored.

**Mocking a cmdlet keeps its original parameter types.** `Mock` generates a proxy that mimics the
real command's parameter sets, including their declared types — so binding a plain test-double
object to a strongly-typed parameter (e.g. `Wait-Job`/`Receive-Job`/`Remove-Job`'s `-Job <Job[]>`)
throws `Cannot convert ... to type "System.Management.Automation.Job"`, even though the call is
mocked. If the cmdlet has an alternate parameter set built on a plain type (e.g. `-Name
<string[]>`), mock through that instead — the production code can identify objects by name too.

# Capturing hook invocations in Pester tests

Capture what a hook received via a **reference type closed over in the hook** — not `$script:`.
`$script:` resolves against whichever `.ps1` file is *executing* when the hook fires, not the file
that defined the hook — so it comes back `$null` once the call crosses into another script (e.g. a
`Mock` firing from inside a different script invoked via `& $script`). A plain variable, closed over
lexically with no `$script:`/`$using:` prefix, works regardless of which file is executing; no
`.GetNewClosure()` needed.

```powershell
$captured = @{}
$hook = { param($x) $captured.x = $x }
```

# Pester code coverage does not cross a process boundary

Pester instruments the process it runs in, so anything a test executes by spawning a child `pwsh` —
the usual way to exercise a script end to end — contributes nothing. Those lines report as *missed*
however thoroughly they are tested, in the same run where the same file's dot-sourced functions
report as covered.

`CodeCoverage.UseBreakpoints = $false` (Pester's profiler-based tracer, and `EXPERIMENTAL` by its
own description) does not change this — measured on a file with both kinds of test, it produced an
identical covered/missed split, and no measurable speed win on a ~350-test suite.

The only lever is structural: give the script an entrypoint guard so its functions can be
dot-sourced, and inject whatever starts the process, so the same logic can be driven in-process.
What's left uncoverable is then just the guard body. Read a sub-100% number on such a file as that
residue rather than as a testing gap.

# Pester 5 gotchas
**No root-level `BeforeEach`/`AfterEach`**: Pester 5.7 fails the whole file with "Each test setup is not supported
in root". Per-test setup goes in each `Describe`.

**`TestDrive:` is shared within a `Context` block** — it is NOT reset between `It` blocks. Use distinct
subdirectory paths per test (e.g. `"TestDrive:\db-test1"`, `"TestDrive:\db-test2"`) to avoid
cross-test contamination when multiple tests in the same `Context` write to the filesystem.

**`Should -Invoke X -Times 0`**: the mock must still be defined in scope — Pester cannot track
calls to an un-mocked command. Add `Mock X { }` in `BeforeEach` even when the test only verifies
the command was never called.

**`Should -Invoke X -Times N` without `-Exactly` means "at least N," not "exactly N."** A regression
test asserting a call happens only once (e.g. proving something is gated/cached) silently passes
even when the code under test calls it twice — add `-Exactly` to actually assert the count.
The count covers every call in the `It` (default `-Scope It`), including calls made by setup steps earlier in it.

**`-BeNull` is null-or-empty, not strict `$null`.** It's a real operator (Pester
prefix-matches it to `BeNullOrEmpty`), so `$null | Should -BeNull`, `'' | Should -BeNull`, and `@() |`
all pass. When you specifically need "is `$null` and not merely empty", use `-Be $null` —
`'' | Should -Be $null` fails.
**Inside a `Mock` body or `-ParameterFilter`, `$PSBoundParameters` doesn't hold the call's parameters**: use
`$PesterBoundParameters`. A filter like `-not $PSBoundParameters.ContainsKey('X')` matches every call, so an
"X was not passed" assertion goes green whether or not X was passed.
**Watch out for backticks in `Should -BeLike` (and `-like`)**
The match strings treat a backtick as a string escape character, independently of Powershell's string-literal 
escaping rules, so a pattern quoting markdown code,
`` '*section `# B` changed*' ``, never matches the literal backticks. Use `?` for them, or `-Match` with
`[regex]::Escape`.
**`<word>` in an `It` name is a template**, expanded from `-ForEach` data, or to nothing when there is none:
`It "writes <dir>/<sessionId>.json"` reports as `writes /.json`. Keep angle brackets out of test names.
**`(Get-Item "TestDrive:\").FullName` has a trailing backslash.** After replacing `\\` with `/` you
get a trailing `/`, so `"$realTestDrive/subdir"` becomes `...//subdir`. This silently breaks path
matching when other tools (git, `Resolve-Path`) normalize to single slashes. Always trim:
`((Get-Item "TestDrive:\").FullName -replace '\\', '/').TrimEnd('/')`.

**`Set-Content -LiteralPath 'TestDrive:\x\f.txt'` writes to `C:\x\f.txt`** (`-Path` resolves correctly), and
the resulting error is non-terminating. In code under test, resolve the directory to a provider path first,
e.g. `(New-Item -ItemType Directory $dir -Force).FullName`.

**Bare top-level code (outside any `Describe`/`BeforeAll`) only runs during discovery**, not during
the run phase. A helper `function` defined at the top of the file, outside `Describe`, exists during
discovery but is gone by the time `It` blocks execute — `CommandNotFoundException`. Move such helpers
inside the outermost `BeforeAll` so they're redefined at run time, in the scope `It` blocks can see.

**`InModuleScope` + `-Focus`**: `InModuleScope` is evaluated at discovery time, but `BeforeAll` runs
at execution time. When the focused file is the first to be discovered, the module isn't loaded yet
and discovery fails. Fix: add a `BeforeDiscovery` block (in addition to `BeforeAll`) to load the
module at discovery time:

```powershell
BeforeDiscovery {
    Import-Module "$PSScriptRoot/PratBase.psd1" -Force
}
BeforeAll {
    Import-Module "$PSScriptRoot/PratBase.psd1" -Force
}
```

**A standalone script invoked directly (`& $script`, not dot-sourced) that calls PratBase-exported
functions (e.g. `Initialize-TestRunDir`, `Write-TestRunResult`) needs
`Import-Module "$PSScriptRoot/PratBase/PratBase.psd1" -Force` in the test's `BeforeAll` first** —
the script itself doesn't import its own module dependencies, so without this the failure surfaces
as a `CommandNotFoundException` several stack frames deep, not at the call site that needed the
import. Sibling adapter tests (`Invoke-DotnetTestWithSummary.Tests.ps1`,
`Invoke-PesterWithSummary.Tests.ps1`) already do this — follow the same pattern for any new
`Invoke-*WithSummary.ps1` test that runs the script for real rather than mocking around it.

**`Mock` on a simple (`$args`-using, non-advanced) function reconstructs its declared named
parameters as extra synthetic tokens appended to `$args`.** E.g. mocking
`function foo([string]$harness,[string]$cwd,[string]$planFile)` and calling
`foo 'H' 'C' 'P' 'extra'` inside the mock body yields
`$args = @('extra', '-harness:', 'H', '-cwd:', 'C', '-planFile:', 'P')`, not just `@('extra')`.
This is a Pester mock-proxy artifact, absent from real (unmocked) execution. Never assert exact
full-array equality (`Should -Be @(...)`) against a mocked function's captured `$args`/overflow-args
— check specific indices or use `-Contains` instead.

# A `-NoNewWindow` child can kill the parent's own script via Ctrl-C

`Start-Process -NoNewWindow` makes the child inherit the console directly. Windows broadcasts a
keyboard Ctrl-C (`CTRL_C_EVENT`) to *every* process attached to that console by default — including
the parent script itself, even while it's blocked in `$proc.WaitForExit()`. If the parent is pwsh,
its own default Ctrl-C handling can abort the parent's script execution the instant the user
interrupts the *child*, even though the child handles the interrupt fine on its own (confirmed: a
child that clearly manages its own Ctrl-C — requiring two presses, no `^C` echo — didn't trigger
this; a child with no such handling did).

Fix: make the parent ignore Ctrl-C only for the duration of the wait, via P/Invoke — nothing on
`System.Diagnostics.Process`/`Start-Process` exposes this directly:

```powershell
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class ConsoleCtrl {
    [DllImport("kernel32.dll", SetLastError=true)]
    public static extern bool SetConsoleCtrlHandler(IntPtr HandlerRoutine, bool Add);
}
"@
[ConsoleCtrl]::SetConsoleCtrlHandler([IntPtr]::Zero, $true)   # this process ignores Ctrl-C
try {
    $proc = Start-Process @spParams
    $proc.WaitForExit()
} finally {
    [ConsoleCtrl]::SetConsoleCtrlHandler([IntPtr]::Zero, $false)   # restore normal handling
}
```

`SetConsoleCtrlHandler(NULL, TRUE)` only affects the *calling* process — the child (and its own
Ctrl-C handling, if any) is untouched, since each process manages its own handler chain
independently.

# $PSScriptRoot-relative paths when moving a script

Before writing a moved script to its new location, audit every `$PSScriptRoot`-relative path —
they resolve relative to where the file lives, so a path correct in `pathbin/` is wrong in `lib/`.

Example: `pathbin/Foo.ps1` uses `"$PSScriptRoot/../lib/Bar.ps1"` → resolves to `lib/Bar.ps1`.
After moving to `lib/Foo.ps1`, the correct path is `"$PSScriptRoot/Bar.ps1"`.
