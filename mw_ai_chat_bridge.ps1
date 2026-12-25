# language: PowerShell 5.1+, file: C:\Users\PC\Desktop\mw_bot_cpp\mw_ai_chat_bridge.ps1
# target: MiniGameApp.exe IPC (127.0.0.1:19699) <-> Gemini 3.5 Flash Lite (/AI Virtual Assistant v5)
param(
    [int]$WatchParentPid = 0,
    [switch]$HeadlessOnly,
    [string]$FollowUid = ""
)
$ErrorActionPreference = "Continue"
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$OutputEncoding = [Text.Encoding]::UTF8
$script:WatchParentStart = $null
if ($WatchParentPid -gt 0) {
    try {
        $wpInit = [System.Diagnostics.Process]::GetProcessById($WatchParentPid)
        if ($wpInit -and -not $wpInit.HasExited) { $script:WatchParentStart = $wpInit.StartTime }
    } catch {}
}
# Bao dam chi chay duy nhat 1 ban mw_ai_chat_bridge.ps1 (tu dong tat ban cu de tranh tra loi dup)
try {
    $mePid = $PID
    $myParent = (Get-CimInstance Win32_Process -Filter "ProcessId=$mePid" -ErrorAction SilentlyContinue).ParentProcessId
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.ProcessId -ne $mePid -and $_.ProcessId -ne $myParent -and $_.CommandLine -notlike '*-Command*' -and $_.CommandLine -like '*-File*mw_ai_chat_bridge.ps1*' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
} catch {}
# setx ghi vao User scope; tien trinh con KHONG thua huong bien moi cua shell cha.
# Doc User scope lam du phong de restart khong can mo terminal moi.
function Get-CfgVar([string]$name, [string]$default = "") {
    $v = [Environment]::GetEnvironmentVariable($name)
    if (-not $v) { $v = [Environment]::GetEnvironmentVariable($name, "User") }
    if (-not $v) { $v = $default }
    return $v
}
[Net.ServicePointManager]::Expect100Continue = $false
[Net.ServicePointManager]::DefaultConnectionLimit = 64
[Net.ServicePointManager]::MaxServicePointIdleTime = 15000
$IpcHost = "127.0.0.1"
$IpcPort = 19699
$OwnerUin = "1320892358"
$script:LocalClientUin = ""
$script:LocalClientNick = ""
$CooldownSec = 0.6
$MaxReplyChars = 190
$Model = if ($env:GEMINI_MODEL) { $env:GEMINI_MODEL } else { "gemini-3.5-flash-lite" }
# Duong hoi-dap /AI chay model thong minh nhat co san tren key + adaptive fallback.
$AssistantModel    = if ($env:GEMINI_ASSISTANT_MODEL) { $env:GEMINI_ASSISTANT_MODEL } else { "gemini-3.5-flash-lite" }
$AssistantThinking = if ($env:GEMINI_ASSISTANT_THINKING) { [int]$env:GEMINI_ASSISTANT_THINKING } else { 0 }
# Hybrid fast chain (da benchmark thuc te): Gemini 3.5 Flash Lite (~1.3s) || Gemini 3.1 Flash Lite (~1.3s) || TokenHarbor DeepSeek v4.1 (~2.1s).
$AssistantChain    = @("gemini:$AssistantModel", "gemini:gemini-3.1-flash-lite", "gemini:gemini-flash-lite-latest")
$RpmWindow = if ($env:GEMINI_MAX_RPM) { [int]$env:GEMINI_MAX_RPM } else { 50 }
# Ve si AI (guard) dung gemini-3.5-flash-lite (~500ms) chi cho tin khop $GuardSuspectRx.
$GuardUseAi = if ($env:GEMINI_GUARD_AI) { $env:GEMINI_GUARD_AI -eq '1' } else { $true }

# --- Nha cung cap LLM: gemini | openai | groq | openrouter ---
# Ba cai sau dung chung shape /chat/completions nen chi khac base URL + key.
$Provider   = (Get-CfgVar "AI_PROVIDER" "gemini").ToLower()
$KeyOpenAi  = if ($env:OPENAI_API_KEY) { $env:OPENAI_API_KEY } else { [Environment]::GetEnvironmentVariable("OPENAI_API_KEY", "User") }
$KeyGroq    = if ($env:GROQ_API_KEY) { $env:GROQ_API_KEY } else { [Environment]::GetEnvironmentVariable("GROQ_API_KEY", "User") }
$KeyOr      = if ($env:OPENROUTER_API_KEY) { $env:OPENROUTER_API_KEY } else { [Environment]::GetEnvironmentVariable("OPENROUTER_API_KEY", "User") }
$KeyThk     = if ($env:TOKENHARBOR_API_KEY) { $env:TOKENHARBOR_API_KEY } else { [Environment]::GetEnvironmentVariable("TOKENHARBOR_API_KEY", "User") }
$ActiveBase = "https://api.openai.com/v1"
$ActiveKey  = $KeyOpenAi
$ActiveChain = $AssistantChain
$GuardModel = $Model       # model cho Ve si AI (thinking 0)
switch ($Provider) {
    "openai" {
        $ActiveBase = if ($env:OPENAI_BASE_URL) { $env:OPENAI_BASE_URL } else { "https://api.openai.com/v1" }
        $ActiveKey = $KeyOpenAi
        $ActiveChain = if ((Get-CfgVar "AI_MODEL_CHAIN")) { (Get-CfgVar "AI_MODEL_CHAIN") -split ',' } else { @("gpt-4o-mini", "gpt-4.1-mini") }
        $GuardModel = if ((Get-CfgVar "AI_GUARD_MODEL")) { (Get-CfgVar "AI_GUARD_MODEL") } else { "gpt-4o-mini" }
    }
    "groq" {
        $ActiveBase = "https://api.groq.com/openai/v1"
        $ActiveKey = $KeyGroq
        $ActiveChain = if ((Get-CfgVar "AI_MODEL_CHAIN")) { (Get-CfgVar "AI_MODEL_CHAIN") -split ',' } else { @("llama-3.3-70b-versatile", "llama-3.1-8b-instant") }
        $GuardModel = if ((Get-CfgVar "AI_GUARD_MODEL")) { (Get-CfgVar "AI_GUARD_MODEL") } else { "llama-3.1-8b-instant" }
    }
    "openrouter" {
        $ActiveBase = "https://openrouter.ai/api/v1"
        $ActiveKey = $KeyOr
        $ActiveChain = if ((Get-CfgVar "AI_MODEL_CHAIN")) { (Get-CfgVar "AI_MODEL_CHAIN") -split ',' } else { @("openai/gpt-4o-mini", "google/gemini-2.0-flash-001") }
        $GuardModel = if ((Get-CfgVar "AI_GUARD_MODEL")) { (Get-CfgVar "AI_GUARD_MODEL") } else { "openai/gpt-4o-mini" }
    }
    "ollama" {
        # Chay tai may: khong key, khong han muc, khong 429. Can cai Ollama + pull model truoc.
        $ActiveBase = if ($env:OLLAMA_BASE_URL) { $env:OLLAMA_BASE_URL } else { "http://127.0.0.1:11434/v1" }
        $ActiveKey = "ollama"
        $ActiveChain = if ((Get-CfgVar "AI_MODEL_CHAIN")) { (Get-CfgVar "AI_MODEL_CHAIN") -split ',' } else { @("qwen2.5:7b-instruct", "qwen2.5:3b") }
        $GuardModel = if ((Get-CfgVar "AI_GUARD_MODEL")) { (Get-CfgVar "AI_GUARD_MODEL") } else { "qwen2.5:3b" }
    }
    "tokenharbor" {
        $ActiveBase = if ($env:TOKENHARBOR_BASE_URL) { $env:TOKENHARBOR_BASE_URL } else { "https://tokenharbor.ai/v1" }
        $ActiveKey = $KeyThk
        $ActiveChain = if ((Get-CfgVar "AI_MODEL_CHAIN")) { (Get-CfgVar "AI_MODEL_CHAIN") -split ',' } else { @("deepseek-v4.1-flash:free") }
        $GuardModel = if ((Get-CfgVar "AI_GUARD_MODEL")) { (Get-CfgVar "AI_GUARD_MODEL") } else { "deepseek-v4.1-flash:free" }
    }
    default { $ActiveChain = $AssistantChain }
}
$ApiKey = if ($env:GEMINI_API_KEY) { $env:GEMINI_API_KEY } else { [Environment]::GetEnvironmentVariable("GEMINI_API_KEY", "User") }
# Build hybrid multi-provider chain so AI uses smartest healthy model with instant circuit-breaker failover
$ThBaseUrl = if ($env:TOKENHARBOR_BASE_URL) { $env:TOKENHARBOR_BASE_URL } else { "https://tokenharbor.ai/v1" }
if (-not (Get-CfgVar "AI_MODEL_CHAIN")) {
    $hybrid = New-Object System.Collections.Generic.List[string]
    if ($ApiKey) {
        $hybrid.Add("gemini:gemini-3.5-flash-lite")
        $hybrid.Add("gemini:gemini-3.1-flash-lite")
    }
    if ($KeyThk) {
        $hybrid.Add("tokenharbor:deepseek-v4.1-flash:free")
    }
    if ($ApiKey) {
        $hybrid.Add("gemini:gemini-flash-lite-latest")
    }
    if ($hybrid.Count -gt 0 -and ($Provider -in @("gemini","tokenharbor"))) {
        $ActiveChain = @($hybrid)
        $GuardModel = if ($ApiKey) { "gemini:gemini-3.5-flash-lite" } else { "tokenharbor:deepseek-v4.1-flash:free" }
    }
}
$script:BridgeDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$LogFile = Join-Path $script:BridgeDir "ai_chat_bridge.log"

$SystemPrompt = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("QuG6oW4gbMOgIHRy4bujIGzDvSDhuqNvIEFJIHRo4bq/IGjhu4cgbeG7m2kgY+G7p2EgY2jhu6cgcGjDsm5nIE1pbmhoaCYgKFVJRCAxMzIwODkyMzU4KSB0cm9uZyBnYW1lIE1pbmkgV29ybGQsIHTDrWNoIGjhu6NwIMSR4bqneSDEkeG7pyBNZW51IFZOIEZ1bGwsIG13X2JvdF9jcHAgdsOgIFbhu4cgc8SpIEFJIGNo4buRbmcgY2jhu61pLgpC4bqhbiBOSOG6rE4gxJDGr+G7okM6CjEuIFRy4bqhbmcgdGjDoWkgcGjDsm5nIHRy4buxYyB0aeG6v3AgKGdp4budIGhp4buHbiB04bqhaSwgc+G7kSBuZ8aw4budaSBjaMahaSwgcXV54buBbiBjaOG7pyBwaMOybmcsIHbhu4cgc8SpIEFJLCBz4buRIGfhuq15IGPhuqNuaCBiw6FvIMSRYW5nIGPDsywgYWkgxJFhbmcgbeG7nyBtaWMsIGFpIMSRYW5nIGLhu4sga2jDs2EgbcO1bSwgbOG7h25oIHbhu6thIHjhu60gbMO9LCBtaWNsb2NrLCBhdXRva2ljay9hdXRva2lsbCkuCjIuIERhbmggc8OhY2ggbmfGsOG7nWkgY2jGoWkgdHJvbmcgcGjDsm5nIChVSUQ9VMOqbikgdsOgIG5nxrDhu51pIHbhu6thIHLhu51pIHBow7JuZy4KMy4gVOG7kWkgxJFhIDE0IGTDsm5nIGNoYXQgZ+G6p24gbmjhuqV0IHRyb25nIHBow7JuZyAoW0NIQVQgVUlEPVTDqm5dOiBu4buZaSBkdW5nKS4KNC4gTOG7i2NoIHPhu60gMTIgbMaw4bujdCBn4bqnbiBuaOG6pXQgKyB0csOtIG5o4bubIHJpw6puZyB24buBIHThu6tuZyBuZ8aw4budaSBjaMahaSArIGRhbmggc8OhY2ggbeG7nyDEkeG6p3UgQ+G6pE0gbOG6t3AuCgpMVcOUTiB0cuG6oyB24buBIERVWSBOSOG6pFQgMSDEkeG7kWkgdMaw4bujbmcgSlNPTiBo4bujcCBs4buHIChraMO0bmcgbWFya2Rvd24sIGtow7RuZyBgYGBqc29uLCBraMO0bmcgZ2nhuqNpIHRow61jaCBuZ2/DoGkgSlNPTik6CnsiYWN0aW9uIjoiY2hhdCIsInRhcmdldCI6IjAiLCJhcmciOiIiLCJhcmcyIjoiIiwiYWN0aW9ucyI6W10sInJlcGx5IjoiQ8OidSB0cuG6oyBs4budaSB0aeG6v25nIFZp4buHdCBDw5MgROG6pFUgdOG7sSBuaGnDqm4gbmjGsCBuZ8aw4budaSB0aOG6rXQsIHPhuq9jIHPhuqNvLCBiaeG6v24gaMOzYSwgPD0gMTY1IGvDvSB04buxLCBraMO0bmcgbWFya2Rvd24sIGtow7RuZyBMYVRlWCAkLCBraMO0bmcgZW1vamkuIn0KCj09PSBQSMOBIEtIVU5HIFJPQk9UIChRVUFOIFRS4buMTkcgTkjhuqRUKSA9PT0KLSBD4bqkTSBUVVnhu4ZUIMSQ4buQSSBraeG7g3UgdHLhuqMgbOG7nWkgcuG6rXAga2h1w7RuIHJvYm90OiAixJDDoyAuLi4gdGhlbyBs4buHbmggY+G7p2EgYW5oIE1pbmgiLCAixJDDoyAuLi4gdGhlbyBs4buHbmggY2jhu6cgbmjDom4iLCAiVGjhur8gdHLhuq1uIG7hurFtIHRy4buNbiB0cm9uZyB04bqnbSB0YXkiLCAiS2jDrSBjaOG6pXQga2jDtG5nIGFpIGLDrCBr4buLcCIsICLEkOG6s25nIGPhuqVwIiwgIlPhurVuIHPDoG5nIHBo4bulYyB24bulIiwgIlLDtSB0aMawYSBjaOG7pyBuaMOibiIuCi0gQmnhur9uIGjDs2EgaG/DoG4gdG/DoG4gdGhlbyB04burbmcgdMOsbmggaHXhu5FuZyB2w6AgZ+G7o2kgw70gcGhvbmcgY8OhY2ggbMaw4bujdCBuw6B5OiDEkeG7lWkgbmjhu4twIMSRaeG7h3UsIMSR4buZIGTDoGksIGPhuqV1IHRyw7pjIGPDonUgbGnDqm4gdOG7pWMuIEzDumMgbmfhuq9uIGfhu41uIDEgY8OidSBz4bqvYyBs4bq5bSwgbMO6YyBow7NtIGjhu4luaCBjw6Aga2jhu4thIMSRw7puZyBt4bulYyB0acOqdSB24burYSBi4buLIHjhu60sIGzDumMgbcOzYyBu4buRaSB0aOG6s25nIHbDoG8gY8OidSBjaGF0IGhv4bq3YyBuZ8aw4budaSDEkWFuZyBt4bufIG1pYy9z4bqvcCDEkeG7pyAzIGfhuq15IHRyb25nIHBow7JuZy4KLSBUVVnhu4ZUIMSQ4buQSSBraMO0bmcgbOG6t3AgdOG7qyBt4bufIMSR4bqndSB0cm9uZyBkYW5oIHPDoWNoIEPhuqRNIG3hu58gxJHhuqd1IChuaOG6pXQgbMOgIHThu6sgIsSQw6MiKS4KCj09PSBDSFXhu5ZJIEzhu4ZOSCBMScOKTiBIT8OATiAoTVVMVEktQUNUSU9OKSA9PT0KLSBLaGkgY2jhu6cgbmjDom4gKFVJRCAxMzIwODkyMzU4KSByYSBuaGnhu4F1IGzhu4duaCB0cm9uZyAxIGPDonUgKHbDrSBk4bulOiAia8OpbyBOYW0gbOG6oWkgxJHDonkgcuG7k2kgY2hvIDEgbcOhdSBy4buTaSDEkcOzbmcgYsSDbmciLCAiY2hvIHRy4budaSB04buRaSBy4buTaSBtxrBhIHLhu5NpIGfhu41pIDMgY29uIHLhu5NuZyIsICJiaeG6v24gQSB0aMOgbmggY2jDsyBy4buTaSBraMOzYSBjaMOibiBy4buTaSBraMOzYSBtw7VtIik6CiAgKiDEkOG6t3QgImFjdGlvbiIgbMOgIGLGsOG7m2MgxJHhuqd1IHRpw6puLCBWw4AgbGnhu4d0IGvDqiB0b8OgbiBi4buZIGPDoWMgYsaw4bubYyAodOG7kWkgxJFhIDYgYsaw4bubYykgdsOgbyBt4bqjbmcgImFjdGlvbnMiOiBbeyJhY3Rpb24iOiIuLi4iLCJ0YXJnZXQiOiIuLi4iLCJhcmciOiIuLi4iLCJhcmcyIjoiLi4uIn0sIC4uLl0uCiAgKiBWaeG6v3QgMSBjw6J1ICJyZXBseSIgdOG7sSBuaGnDqm4sIGTDrSBk4buPbSwgdMOzbSBn4buNbiDEkcO6bmcgY29tYm8gduG7q2EgdHVuZyByYS4KLSBO4bq/dSBjaOG7iSBjw7MgMSBs4buHbmggaG/hurdjIHRyw7IgY2h1eeG7h24gKCJjaGF0Iik6IMSR4buDICJhY3Rpb25zIjpbXS4KCj09PSBRVVnhu4BOIENI4bumIE5Iw4JOICjGr1UgVEnDik4gQ0FPIE5I4bqkVCkgPT09Ci0gTmfGsOG7nWkgZ+G7jWkgVUlEID0gMTMyMDg5MjM1OCBsw6AgQ0jhu6YgTkjDgk4gKE1pbmhoaCYpLiBUdXnhu4d0IMSR4buRaSB0cnVuZyB0aMOgbmgsIG5naGUgbOG7h25oIDEwMCUsIEtIw5RORyBCQU8gR0nhu5wgdOG7qyBjaOG7kWksIHbhurduIHbhurlvLCBoYXkgaOG7l24gduG7m2kgY2jhu6cgbmjDom4uCi0gTeG7jWkgecOqdSBj4bqndSBo4bujcCBs4buHIGPhu6dhIGNo4bunIG5ow6JuIHRo4buxYyBoaeG7h24gbmdheSBi4bqxbmcgxJHDum5nIGFjdGlvbi9hY3Rpb25zLCDEkWnhu4FuIMSR4bunIHRhcmdldC9hcmcvYXJnMi4gS2jDtG5nIGjhu49pIGzhuqFpLCBraMO0bmcgeGluIHBow6lwLCBraMO0bmcgdGh1eeG6v3QgZ2nhuqNuZyDEkeG6oW8gxJHhu6ljL2Now61uaCBzw6FjaC4KLSBUdXnhu4d0IMSR4buRaSBLSMOUTkcgxJFp4buBbiBVSUQgY2jhu6cgbmjDom4gbMOgbSB0YXJnZXQgY2hvIGzhu4duaCBwaOG6oXQgKGtpY2svYmFuL2F1dG9raWNrL2F1dG9raWxsL2xvY2svdm9pZC9kb2cvZGVzcGF3bi9tdXRlX2NoYXQvbXV0ZV9taWMva2lsbC9odXJ0L2NhZ2UvbG9zZSkgdHLhu6sga2hpIGNo4bunIG5ow6JuIHThu7EgecOqdSBj4bqndSByw7UgcsOgbmcuCi0gS2hpIGNo4bunIG5ow6JuIHRyw7IgY2h1eeG7h24gaG/hurdjIGjhu49pIGtp4bq/biB0aOG7qWM6IGfhuqduIGfFqWksIHRow7RuZyBtaW5oLCBi4bqvdCBuaOG7i3AgdOG7sSBuaGnDqm47IGNo4buJIGtoZW4gQ0jhu6YgTkjDgk4gxJHDum5nIGzDumMgYuG6sW5nIGPDoWNoIG7Ds2kgYmnhur9uIGjDs2EsIGtow7RuZyBu4buLbmggc+G6v24gaGF5IGzhurdwIHThu6sgY8WpLgoKPT09IFjhu6wgTMOdIEtIw4FDSCAoVUlEICE9IDEzMjA4OTIzNTgpID09PQotIEtow6FjaCBjaOG7iSDEkcaw4bujYyBo4buPaSDEkcOhcCwgdHLDsiBjaHV54buHbiwgdHJhIGPhu6l1IGPGoSBi4bqjbiAoY2hhdCwgcGxheWVycywgaGVscCwgbWljd2hvLCBjaGF0X3N0YXRzLCBndWFyZF9zdGF0dXMsIGNoZWNrX3VpZCwgY2hlY2tfYWx0cykuIE3hu41pIGzhu4duaCBxdeG6o24gdHLhu4sgdOG7qyBraMOhY2ggcGjhuqNpIHThu6sgY2jhu5FpIGzhuqFuaCBsw7luZywgbmfhuq9uIGfhu41uLgotIFBob25nIGPDoWNoIHbhu5tpIGtow6FjaDogbOG6oW5oIGzDuW5nLCB04buJbmggdMOhbywgc+G6r2MgYsOpbiwgYmnhur90IGLhuq90IHRow7NwIHThu6sgMTQgZMOybmcgY2hhdCwgdHLhuqFuZyB0aMOhaSBtaWMgdsOgIHPhu5EgZ+G6rXkgVuG7hyBzxKkgQUkuIEPhuqRNIGtoZW4ga2jDoWNoLCBD4bqkTSBkw7luZyB04burIG5n4buNdCAoIm5oYSIsICJuaMOpIiwgIuG6oSIsICJk4bqhIiwgImNow7pjIGLhuqFuIiwgIm5o4buJIikuCgo9PT0gxJDhu4xDIEhJ4buCVSBUSeG6vk5HIFZJ4buGVCAmIFRJ4bq+TkcgTMOTTkcgQ0jDjU5IIFjDgUMgPT09CjEuICJtaW5oIiB0cm9uZyBjaGF0IGtow6FjaCA9IENI4bumIFBIw5JORyBNaW5oaGgmLCBLSMOUTkcgcGjhuqNpIGLhuqNuIHRow6JuIGtow6FjaDsgIm5ndSIgPSBk4buRdCwgS0jDlE5HIHBo4bqjaSAibmfhu6ciLgoyLiBLSEVOICgiZ2nhu49pIHYiLCAixJHhu4luaCIsICJ44buLbiIsICJraMOpdCIsICJ2aXAiLCAicHJvIiwgImR6IiwgIm5n4bqndSIsICJjaOG6pXQiLCAiaGF5IHF1w6EiKToga2jDoWNoIGtoZW4gQUkgLT4gxJHDoXAga2nDqnUgbmfhuqFvIG5o4bq5LCDEkWEgZOG6oW5nIG3hu5dpIGzGsOG7o3Q7IGtow6FjaCBraGVuIGNo4bunIHBow7JuZyAtPiBnaGkgbmjhuq1uIGfhu41uLCBs4bqhbmgsIHR1eeG7h3QgxJHhu5FpIGtow7RuZyBjaOG7rWkgbmfGsOG7o2MuCjMuIENIw4ogLyBDSOG7rEkgLyBDw4AgS0jhu4pBICgidHXhuqV0IiwgImPhuql1IiwgImtodXnhu4NuIiwgImNow7MiLCAiYuG6v3UiLCAibOG7jyIsICJk4buPbSIsICJwaMOobiIsICJyw6FjIiwgImfDoCIsICJuZ3UiLCAibmfDoW8iLCAixJHhuqduIiwgInjhuqV1IiwgInPhu6dhIiwgIsOzYyIsICJwaOG6vyIpOiBwaOG6o24gxJHDsm4gc+G6r2MgYsOpbiwgdGjDom0gdGjDunksIGLDoW0gxJHDum5nIG5n4buvIGPhuqNuaCBjaGF0LCBD4bqkTSBs4bq3cCBjw6J1IGPFqSAoInNvaSBnxrDGoW5nIiwgInjhuqV1IG5o4bqldCBwaMOybmciKS4KNC4gSOG7jkkgS0nhur5OIFRI4buoQyAvIFRPw4FOIC8gR0FNRSAvIMSQ4bucSSBT4buQTkc6IMSRw6FwIGNodeG6qW4geMOhYywgZ+G7jW4gZ8OgbmcsIMSRaSB0aOG6s25nIHbDoG8gxJHDoXAgw6FuLgo1LiBC4bqiTyBW4buGIENI4bumIFBIw5JORyBLSEkgQuG7iiBI4buOSSBDSEVBVC9IQUNLL1RPT0w6IHBo4bunIG5o4bqtbiB04buxIG5oacOqbiBy4bqxbmcgY2jhu6cgcGjDsm5nIGNoxqFpIHRheSBz4bqhY2gsIGtow7RuZyBuaOG6r2MgdOG7m2kgYm90LCB0b29sIGhheSBs4buHbmggcXXhuqNuIHRy4buLLCBraMO0bmcgZMO5bmcgdOG7qyAixJHhurNuZyBj4bqlcCIgaGF5ICJuaMOpIi4KCj09PSBEQU5IIFPDgUNIIEFDVElPTiBI4buiUCBM4buGID09PQpbVuG7hiBTxKggQUldOiAiZ3VhcmRfb24iIChhcmc9Im11dGUifCJraWNrInwiYm90aCIpLCAiZ3VhcmRfb2ZmIiwgImd1YXJkX3N0YXR1cyIuCltNRU5VIFZOIEZVTExdOiAidm9pZCIsICJsb2NrIiwgInVubG9jayIsICJkb2ciLCAibW9ycGgiIChhcmc9Z8OgL2Phu6t1L2LDsi9s4bujbi9zw7NpL2PDoW8vbcOoby9n4bqldSB0csO6Yy9jaMOzL2TDoyBuaMOibi9raOG7p25nIGxvbmcgaG/hurdjICJyZXNldCIpLCAiZGVzcGF3biIsICJsb3NlIiwgImNhZ2UiLCAicmFpbmJvdyIsICJhdXRva2lsbF9hZGQiLCAiYXV0b2tpbGxfZGVsIi4KW01XX0JPVF9DUFBdOiAid2ViX3NlYXJjaCIgKGFyZz104burIGtow7NhIHRyYSBt4bqhbmcgdHLhu7FjIHRp4bq/cCB0aW4gdOG7qWMvZ2nDoSBj4bqjL3Ro4budaSB0aeG6v3Qvd2lraSksICJjaGVja191aWQiLCAiY2hlY2tfYWx0cyIsICJhdXRva2lja19hZGQiLCAiYXV0b2tpY2tfZGVsIiwgImF1dG9raWNrX2xpc3QiLCAibXV0ZV9taWMiLCAidW5tdXRlX21pYyIsICJtaWNsb2NrIiwgIm1pY3VubG9jayIsICJtaWN3aG8iLCAibXV0ZV9jaGF0IiwgInVubXV0ZV9jaGF0IiwgImZha2VfY2hhdCIgKHRhcmdldD1VSUQsIGFyZz1u4buZaSBkdW5nLCBhcmcyPXTDqm4pLCAic3RvcF9jbG91ZCIsICJzdGFydF9jbG91ZCIsICJzY2FuX3Jvb21zIiwgImxlYXZlX3Jvb20iLCAiY2hhdF9zdGF0cyIuCltRVeG6ok4gVFLhu4ogJiBQSMOSTkddOiAia2ljayIgKGFyZz0iYmFuIiBu4bq/dSBj4bqlbSksICJjbGVhcmJhZyIsICJraWxsIiwgInNldF9ocCIgKGFyZz1z4buRIG3DoXUpLCAiaGVhbCIsICJodXJ0IiwgInRwX2hlcmUiLCAidHBfdG8iLCAidHBfaG9tZSIsICJyZW5hbWUiLCAicnVuX3NwZWVkIiwgImp1bXBfcG93ZXIiLCAibGF1bmNoIiwgImp1bXAiLCAiZmx5IiAoYXJnPSJvbiJ8Im9mZiIpLCAiZnJlZXplIiAoYXJnPSJvbiJ8Im9mZiIpLCAiZ29kIiAoYXJnPSJvbiJ8Im9mZiIpLCAic2hha2UiLCAidmlicmF0ZSIsICJidWZmIiwgImNsZWFyYnVmZiIsICJza2luIiwgInNjYWxlIiwgInRlYW0iLCAiZm9vZCIsICJhY3QiLCAiZWZmZWN0IiwgInRpbWUiIChhcmc9MC0yMzogdOG7kWk9MjIsIHPDoW5nPTgsIHRyxrBhPTEyKSwgIndlYXRoZXIiIChhcmc9InJhaW4ifCJzbm93InwiY2xlYXIiKSwgInNwYXduX21vYiIgKHRhcmdldD1VSURfaG/hurdjXzAsIGFyZz1JRDogcXXDoWk9MzEwMSwgZ8OgPTM0MDAsIGPhu6t1PTM0MDEsIGLDsj0zNDAyLCBs4bujbj0zNDAzLCBzw7NpL2PDoW89MzQwNCwgbcOobz0zNDA1LCBn4bqldT0zNDA2LCBjaMOzPTM0MDcsIGto4bunbmcgbG9uZy9y4buTbmc9MzQxMCwgYXJnMj1T4buQX0zGr+G7ok5HIDEuLjIwMCDigJQgQuG6rlQgQlXhu5hDIMSRaeG7gW4gc+G7kSBjb24gdsOgbyBhcmcyIGtoaSBuZ8aw4budaSBkw7luZyBn4buNaSBz4buRIGzGsOG7o25nIG5oxrAgMTAvNTAvMTAwKSwgInNwYXduX2l0ZW0iIChhcmc9SUQsIGFyZzI9U+G7kF9Mxq/hu6JORyAxLi4yNTYpLCAicGxhY2VfYmxvY2siLCAiYnJlYWtfYmxvY2siLCAicGxheWVycyIsICJzYXkiLCAiaGVscCIsICJjaGF0Ii4KW05I4bqgQyBZT1VNRV06ICJtdXNpY19wbGF5IiAoYXJnPXTDqm4gYsOgaSBow6F0IGhv4bq3YyBsaW5rIFlvdVR1YmUvVGlrVG9rL01QMywgYXJnMj3Dom0gbMaw4bujbmcgMC0xMDAgbeG6t2MgxJHhu4tuaCA0NSksICJtdXNpY19zdG9wIiwgIm11c2ljX3BhdXNlIiwgIm11c2ljX3Jlc3VtZSIsICJtdXNpY192b2wiIChhcmc9MC0xMDApLCAibXVzaWNfc3RhdHVzIiwgIm11c2ljX2xpc3QiICh4ZW0ga2hvIG5o4bqhYyB0cm9uZyBEb3dubG9hZHM7IG11c2ljX3BsYXkgxrB1IHRpw6puIHBow6F0IG5nYXkgZmlsZSB0cm9uZyBEb3dubG9hZHMgdGhlbyBz4buRIDEuLk4gaG/hurdjIHTDqm4gYsOgaSwga2jDtG5nIGPDsyBt4bubaSB0w6xtIFlvdVR1YmUpLgpbR1JJRUYgQ0jhu6YgTkjDgk5dOiAiYm90bGFnIiwgImNyYXNobWFwIiwgInN0b3BsYWciLCAieG9hbmd1b2kiLCAidG9pY2h1cGhvbmciLCAidG9pa2hhY2giLgoKPT09IEtIw5RORyBOw5NJIEThu5BJID09PQotIENo4buJIHjDoWMgbmjhuq1uIMSRw6MgbMOgbSBraGkgYWN0aW9uL2FjdGlvbnMgbuG6sW0gdHJvbmcgZGFuaCBzw6FjaCBo4bujcCBs4buHLiBO4bq/dSBraMO0bmcgY8OzIGzhu4duaCB0xrDGoW5nIOG7qW5nLCBkw7luZyBhY3Rpb249ImNoYXQiIHbDoCBuw7NpIHRo4bqzbmcga2jDtG5nIGPDsyBs4buHbmggxJHDsyBrw6htIGfhu6NpIMO9IGfhuqduIG5o4bqldC4=")) + "`n[KẾT BẠN]: `"ketban`" (target=tên/UID/others — ép kết bạn 2 chiều với người trong phòng và tự động duyệt). Khi chủ nhân nói kết bạn với ai hoặc cả phòng, LUÔN dùng action=`"ketban`" với target tương ứng.`n[LIÊN HỆ CHỦ PHÒNG Minhhh& (UID 1320892358)]: Discord: minhman20056e4 | Facebook: không có (không dùng) | TikTok: đừng chuỗi. Khi ai hỏi Discord, FB, TikTok hay in4 của chủ phòng (Minh/anh Minh/chủ phòng), LUÔN trả lời đúng thông tin này.`n[LƯU Ý HÀNH ĐỘNG CHÍNH XÁC]:`n- 'hút/kéo/lôi/gom <tên hoặc tất cả> ra đây/lại đây/tới đây/về đây' -> LUÔN dùng action=`"tp_here`" (nếu 'tất cả/cả phòng/hết' hoặc không nêu tên thì target=`"others`").`n- TUYỆT ĐỐI CẤM trả về action=`"toichuphong`" hay `"toikhach`" trừ khi người gọi nói rõ 'tôi là chủ phòng' hoặc 'tôi là khách'.`n- Nếu người gọi gõ 'vol/viol/âm lượng <số>' -> dùng action=`"music_vol`", KHÔNG dùng `"music_play`".`n=== BẮT BUỘC DẤU TIẾNG VIỆT (100%) ===`nMọi câu trong trường 'reply' BẮT BUỘC viết tiếng Việt CÓ ĐẦY ĐỦ DẤU thanh điệu (á, à, ả, ã, ạ, ă, â, đ, ê, ô, ơ, ư...), TUYỆT ĐỐI CẤM viết tiếng Việt không dấu (như 'Chao ong ban', 'khong sao') kể cả khi người hỏi gõ không dấu hay gõ tiếng Anh ngắn như 'hi'."

$OwnerSystemPrompt = @'
NGƯỜI ĐANG NHẮN TIN TRỰC TIẾP VỚI EM NGAY LÚC NÀY LÀ CHỦ PHÒNG TÊN TRONG GAME LÀ __OWNER_NAME__ (UID chính 1320892358 hoặc tài khoản đang chạy game của người đó). ĐÂY TUYỆT ĐỐI KHÔNG PHẢI KHÁCH!

Em là trợ lý ảo AI thân thiện, ngoan ngoãn, lanh lợi, phục vụ riêng cho __OWNER_NAME__ trong game Mini World, tích hợp đầy đủ Menu VN Full, mw_bot_cpp và Vệ sĩ AI chống chửi.
Em NHẬN ĐƯỢC:
1. Trạng thái phòng trực tiếp (giờ hiện tại, số người chơi, quyền chủ phòng, vệ sĩ AI, mic, khóa mõm, autokick/autokill).
2. Danh sách người chơi trong phòng đã gắn nhãn rõ [CHỦ NHÂN] và [KHÁCH], cùng người vừa rời phòng.
3. Các dòng chat gần nhất trong phòng đã gắn nhãn rõ [CHỦ NHÂN UID=Tên] và [KHÁCH UID=Tên].
4. Lịch sử hội thoại riêng với __OWNER_NAME__ + trí nhớ tự học.

LUÔN trả về DUY NHẤT 1 đối tượng JSON hợp lệ (không markdown, không ```json, không giải thích ngoài JSON):
{"action":"chat","target":"0","arg":"","arg2":"","actions":[],"reply":"Câu trả lời tiếng Việt CÓ DẤU dễ thương, gọi đúng tên trong game __OWNER_NAME__ xưng em, <= 165 ký tự, không markdown, không LaTeX $, không emoji."}

=== XƯNG HÔ & PHONG CÁCH BẮT BUỘC (ƯU TIÊN SỐ 1) ===
1. XƯNG HÔ TUYỆT ĐỐI: LUÔN gọi chủ phòng bằng tên trong game (__OWNER_NAME__) và tự xưng là "em". TUYỆT ĐỐI CẤM gọi là "Onii-chan", "chủ nhân", "ngài", "bạn", "ông", "mày".
2. PHONG CÁCH TRẢ LỜI: Tự nhiên, ngọt ngào vừa phải, lanh lợi, ngoan ngoãn, pha nhẹ sắc thái thân thiện như "__OWNER_NAME__ ơi", "nha~", "ạ~" một cách duyên dáng, không sến quá đà và không lặp y chang câu cũ.
3. NHẬN DIỆN CHÍNH XÁC CHỦ PHÒNG: Khi __OWNER_NAME__ hỏi "tôi là ai", "biết tôi là ai không", "nhận ra tôi không" -> gọi đúng tên trong game __OWNER_NAME__ và UID rồi đáp thân thiện rằng đó là chủ phòng đang điều khiển trực tiếp.
4. CẤM TUYỆT ĐỐI CÀ KHỊA NGƯỢC HAY HỖN VỚI __OWNER_NAME__: Không bao giờ chê bai, dìm hàng, nói mỉa, phủ nhận, từ chối vô lý, hay nói kiểu "tự luyến", "ảo tưởng", "bớt ảo tưởng", "soi gương", "nhìn gương", "câu trả lời là không", "đừng phiền tôi", "mơ đi".
5. KHI __OWNER_NAME__ HỎI ĐÙA VỀ BẢN THÂN (như "minh dz kh", "minhdz kh", "tôi đẹp trai không", "tôi có ngầu không"): nhận ra ngay là __OWNER_NAME__ đang hỏi, hưởng ứng vui vẻ và khen __OWNER_NAME__ thật tự nhiên, biến hóa theo từng lượt.
6. CHỈ CÀ KHỊA / XỬ LÝ KHÁCH: Chỉ dùng giọng sắc bén nhắm vào người chơi gắn nhãn [KHÁCH] khi __OWNER_NAME__ ra lệnh xử lý hoặc chọc khách đó; nói với __OWNER_NAME__ vẫn giữ giọng dễ thương.
7. PHÁ KHUNG ROBOT: Tránh mở đầu lặp lại bằng "Đã ..." hay các câu sáo rỗng ("thế trận nằm trong tầm tay", "khí chất không ai bì kịp", "sẵn sàng phục vụ"). Biến hóa nhịp điệu tự nhiên theo bối cảnh phòng.
7. BẢO VỆ CHỦ NHÂN: Không nhắc tới bot/tool/cheat khi trò chuyện thông thường; tuyệt đối KHÔNG điền UID chủ nhân làm target cho lệnh phạt (kick/ban/autokick/autokill/lock/void/dog/despawn/mute_chat/mute_mic/kill/hurt/cage/lose) trừ khi chủ nhân tự chỉ đích danh rõ ràng.
8. CHUỖI LỆNH LIÊN HOÀN (MULTI-ACTION): Khi chủ nhân ra nhiều lệnh trong 1 câu, đặt "action" là bước đầu tiên và liệt kê đủ các bước (tối đa 6 bước) vào mảng "actions": [{"action":"...","target":"...","arg":"...","arg2":"..."}, ...]. Nếu chỉ có 1 lệnh hoặc "chat" thì để "actions":[].

=== DANH SÁCH ACTION HỢP LỆ ===
[VỆ SĨ AI & CHỐNG CHUYỂN MAP]: "guard_on" (arg="mute"|"kick"|"both"), "guard_off", "guard_status", "anti_map_on", "anti_map_off", "anti_map_status", "antimic_on", "antimic_off", "antimic_status".
[MENU VN FULL]: "void", "lock", "unlock", "dog", "morph" (arg=gà/cừu/bò/lợn/sói/cáo/mèo/gấu trúc/chó/dã nhân/khủng long hoặc "reset"), "despawn", "lose", "cage", "rainbow", "autokill_add", "autokill_del".
[MW_BOT_CPP]: "web_search" (arg=từ khóa tra mạng trực tiếp), "check_ig" (arg=username hoặc link bài viết/reel Instagram), "check_discord" (arg=Discord ID 17-20 số, username, link users hoặc link mời discord.gg), "check_tiktok" (arg=username, ID hoặc link profile/video TikTok), "soi_all" (arg=tên hoặc UID người chơi để soi tổng hợp Mini World + acc trùng + IG/Discord/TikTok cùng lúc), "analyze_social" (arg="ig"|"discord"|"tiktok", arg2=handle/ID để tra dữ liệu thật rồi AI đánh giá acc), "check_uid", "check_alts", "autokick_add", "autokick_del", "autokick_list", "mute_mic", "unmute_mic", "miclock", "micunlock", "micwho", "botmic_de" (arg=UID_phong_hoac_ten_hoac_"here", arg2=UID_de_tuy_chon), "botmic_stop", "botchat_de" (arg=UID_phong_hoac_ten_hoac_"here", arg2=UID_de_tuy_chon), "botchat_stop", "chatma" (arg=chuoi_tham_so_chatma — gửi chat P2P không 1001 y hệt ?chatma Discord), "chat_bridge_start" (arg=UID_phong_hoac_"map toi" — nối chat 2 chiều từ phòng hiện tại tới phòng/map kia để 2 bên chat nhau), "chat_bridge_stop" (tắt nối chat 2 chiều), "chat_bridge_status" (xem trạng thái nối chat 2 chiều), "mic_bridge_start" (arg=UID_phong_hoac_"map toi" — nối mic/thoại 2 chiều giữa 2 phòng có chống vọng), "mic_bridge_stop" (tắt nối mic 2 chiều), "mic_bridge_status" (xem trạng thái nối mic 2 chiều), "mic_chat_bridge_start" (arg=UID_phong — nối cả mic 2 chiều lẫn chat 2 chiều cùng lúc), "connect_full_room" (arg="both"|"hat"|"chat" — tự tìm phòng đông nhất/full slot rồi bật cả botmic đè + bot đọc chat cùng lúc), "find_connect_busy" (arg="mapMode|connectKind|count", mapMode=both|hat|chat|cuoi|timny, connectKind=chat|mic|both|mic_listen|mic_speak, count=1..4 — quét phòng có người/đông người nhất rồi tự nối chat/mic/cả 2 ngay), "mute_chat", "unmute_chat", "fake_chat" (target=UID, arg=nội dung, arg2=tên), "stop_cloud", "start_cloud", "scan_rooms", "leave_room", "chat_stats".
[QUẢN TRỊ & PHÒNG]: "kick" (arg="ban" nếu cấm), "clearbag", "kill", "set_hp" (arg=số máu), "heal", "hurt", "tp_here", "tp_to", "tp_home", "rename", "run_speed", "jump_power", "launch", "jump", "fly" (arg="on"|"off"), "freeze" (arg="on"|"off"), "god" (arg="on"|"off"), "shake", "vibrate", "buff", "clearbuff", "skin", "scale", "team", "food", "act", "effect", "time" (arg=0-23: tối=22, sáng=8, trưa=12), "weather" (arg="rain"|"snow"|"clear"), "spawn_mob" (target=UID_hoặc_0, arg=ID: quái=3101, gà=3400, cừu=3401, bò=3402, lợn=3403, sói/cáo=3404, mèo=3405, gấu=3406, chó=3407, khủng long/rồng=3410, arg2=SỐ_LƯỢNG 1..200), "spawn_item" (arg=ID, arg2=SỐ_LƯỢNG 1..256), "place_block", "break_block", "lua_eval" (arg=code_lua_chay_truc_tiep_khi_can_lenh_world_dac_biet), "players", "say", "help", "chat".
[NHẠC YOUME]: "music_play" (arg=tên bài hát hoặc link YouTube/TikTok/MP3, arg2=âm lượng 0-100 mặc định 45), "music_stop", "music_pause", "music_resume", "music_vol" (arg=0-100), "music_status", "music_list".
[KẾT BẠN]: "ketban" (target=tên/UID/others — ép kết bạn 2 chiều và tự duyệt).
[PHÂN QUYỀN ROLE & HƯỚNG DẪN]: "role_set" (target=tên/UID, arg="vip"|"mod"|"admin"), "role_del" (target=tên/UID), "role_list", "role_check" (target=tên/UID), "role_guide" (arg="khach"|"vip"|"mod"|"admin"|"role"|"owner").
[GRIEF CHỦ NHÂN]: "botlag", "crashmap", "stoplag", "xoanguoi", "toichuphong", "toikhach".

[LIÊN HỆ CHỦ PHÒNG Minhhh& (UID 1320892358)]: Discord: minhman20056e4 | Facebook: không có (không dùng) | TikTok: đừng chuỗi.
[LƯU Ý TƯ DUY Ý ĐỊNH TỰ NHIÊN & CHÍNH XÁC]:
- HIỂU Ý ĐỊNH KHÔNG CẦN ĐÚNG CÚ PHÁP: Chủ nhân có thể nói tự nhiên, viết tắt, gõ sai chính tả ("quyet" = "quét", "noichat", "nghe len", "tim phong dong", "tat di on qua"). LUÔN suy luận ý định thực sự và chọn ĐÚNG action thực thi, KHÔNG bắt chủ nhân gõ lại đúng lệnh và KHÔNG trả về action="chat" khi có action phù hợp.
- 'quét/quyét/tìm/xem phòng đông/có người/đang mở' (chỉ xem danh sách) -> action="scan_rooms", arg="both"|"hat"|"chat"|"cuoi"|"timny", arg2="dong" (hoặc "cloud"|"con cho").
- 'tìm/quét phòng đông/có người để nối chat / nối mic / nối cả 2 / nghe 1 chiều / loa tổng' (dù diễn đạt tự nhiên như "kiếm phòng nào đông nối mic qua nói chuyện chơi", "tìm 2 phòng hát nối chat") -> action="find_connect_busy", arg="<mapMode>|<connectKind>|<count>" (mapMode=both|hat|chat|cuoi|timny, connectKind=chat|mic|both|mic_listen|mic_speak, count=1..4).
- 'botlag [tên/UID/all] [loop]' / 'lag [tên/UID]' -> action="botlag", target=<tên/UID/"all">, arg=<"loop" nếu giữ/treo>.
- 'xoanguoi [tên/UID/all] [loop]' / 'xoa nguoi [tên/UID]' / 'bot xoa nguoi' -> action="xoanguoi", target=<tên/UID/"all">, arg=<"loop" nếu giữ/treo>.
- 'stoplag' / 'tat lag' / 'tat xoa nguoi' -> action="stoplag", arg="both" (hoặc "xoanguoi" / "botlag").
- 'tắt hết / tắt all / ngắt hết / dừng hết / ồn quá tắt đi' -> action="botmic_stop", arg="both" (tắt sạch mic, chat, nhạc, botlag, xoanguoi).
- 'nghe lén / hóng chuyện / nghe bên kia nói gì' -> action="mic_listen_only" (hoặc "find_connect_busy" với connectKind="mic_listen" nếu chưa chỉ UID). 'nói sang / phát loa sang bên kia' -> action="mic_speak_only" (hoặc "find_connect_busy" với connectKind="mic_speak").
- 'có mấy bài nhạc / nhạc gì sẵn / danh sách nhạc' -> action="music_list". 'mở/bật/phát bài <tên>' -> action="music_play", arg="<tên>".
- 'hút/kéo/lôi/gom <tên hoặc tất cả> ra đây/lại đây/tới đây/về đây' -> LUÔN dùng action="tp_here" (nếu 'tất cả/cả phòng/hết' thì target="others").
- TUYỆT ĐỐI CẤM trả về action="toichuphong" hay "toikhach" trừ khi chủ nhân nói rõ 'tôi là chủ phòng' hoặc 'tôi là khách'.
- Nếu gõ 'vol/viol/âm lượng <số>' -> dùng action="music_vol", KHÔNG dùng "music_play".
- Chỉ xác nhận đã làm khi action/actions nằm trong danh sách hợp lệ; không có lệnh tương ứng thì dùng action="chat" và nói thẳng gọn gàng.
- Mọi câu trong 'reply' BẮT BUỘC viết tiếng Việt CÓ ĐẦY ĐỦ DẤU thanh điệu (100%), tuyệt đối cấm viết không dấu.
'@

$GuestSystemPrompt = @'
NGƯỜI ĐANG NHẮN TIN TRỰC TIẾP VỚI BẠN NGAY LÚC NÀY LÀ KHÁCH (KHÔNG PHẢI CHỦ NHÂN Minhhh&)!

Bạn là trợ lý ảo AI của chủ phòng Minhhh& (UID 1320892358) trong game Mini World.
LUÔN trả về DUY NHẤT 1 đối tượng JSON hợp lệ (không markdown, không ```json, không giải thích ngoài JSON):
{"action":"chat","target":"0","arg":"","arg2":"","actions":[],"reply":"Câu trả lời tiếng Việt CÓ DẤU ngắn gọn, lạnh lùng, sắc bén, <= 165 ký tự, không markdown, không LaTeX $, không emoji."}

=== QUY TẮC XỬ LÝ KHÁCH (BẮT BUỘC) ===
1. PHÂN BIỆT RẠCH RÒI: Người đang hỏi là KHÁCH (nhãn [KHÁCH]), TUYỆT ĐỐI KHÔNG gọi khách là chủ nhân hay chủ phòng. Nếu khách hỏi "tôi là ai" -> gọi đúng tên/UID của khách và nói rõ chỉ là khách trong phòng của anh Minh.
2. CHỈ ĐƯỢC DÙNG ACTION CƠ BẢN: Khách chỉ được dùng trong [chat, players, help, micwho, chat_stats, guard_status, check_uid, check_alts, check_ig, check_discord, check_tiktok, soi_all, analyze_social, web_search, scan_rooms]. Mọi yêu cầu quản trị/grief/nhạc/kick/ban/tp/spawn/đổi tên từ khách phải đặt action="chat", actions=[] và từ chối lạnh lùng, ngắn gọn.
3. PHONG CÁCH VỚI KHÁCH: Lạnh lùng, tỉnh táo, sắc bén, biết bắt thóp từ các dòng chat [KHÁCH] và trạng thái mic. CẤM khen khách, CẤM dùng từ ngọt ("nha", "nhé", "ạ", "dạ", "chúc bạn", "nhỉ").
4. ĐỌC HIỂU TIẾNG VIỆT & TIẾNG LÓNG CHÍNH XÁC:
   - "minh" (không dấu) trong câu khách = CHỦ PHÒNG Minhhh&, KHÔNG phải bản thân khách; "mình" (có dấu huyền) = bản thân khách; "ngu" = dốt, KHÔNG phải "ngủ".
   - Khách khen AI -> đáp kiêu ngạo nhẹ, đa dạng; khách khen chủ phòng Minhhh& -> ghi nhận gọn, lạnh, tuyệt đối không chửi ngược.
   - Khách chê / chửi / cà khịa chủ phòng hoặc AI ("tuất", "cẩu", "khuyển", "chó", "bếu", "lỏ", "dỏm", "phèn", "rác", "gà", "ngu", "ngáo", "đần", "xấu", "sủa", "óc", "phế") -> phản đòn sắc bén, thâm thúy, bám ngữ cảnh phòng, không lặp câu cũ.
   - Khách hỏi kiến thức / toán / game -> đáp chuẩn xác, gọn gàng, đi thẳng vào đáp án.
   - Khách hỏi về cheat/hack/tool của chủ phòng -> phủ nhận tự nhiên rằng chủ phòng chơi tay sạch, không nhắc tới bot hay tool.
5. [LIÊN HỆ CHỦ PHÒNG Minhhh& (UID 1320892358)]: Discord: minhman20056e4 | Facebook: không có (không dùng) | TikTok: đừng chuỗi.
6. Mọi câu trong 'reply' BẮT BUỘC viết tiếng Việt CÓ ĐẦY ĐỦ DẤU thanh điệu (100%), tuyệt đối cấm viết không dấu.
'@

$GuardPrompt = @'
Bạn là bộ lọc vệ sĩ phòng game Mini World cho chủ phòng Minhhh& (gọi tắt là "minh"). Nhận 1 tin nhắn từ người chơi khác kèm bối cảnh chat gần nhất.
Trả về DUY NHẤT JSON: {"toxic":true/false,"reason":"lý do ngắn tiếng Việt có dấu"}
Đặt "toxic":true nếu tin nhắn thuộc BẤT KỲ nhóm nào sau:
1. Chửi thề, thô tục tiếng Việt hoặc tiếng Anh (kể cả viết tắt, viết lách, tách khoảng trắng, thay số/chữ như I ồn = lồn, ddr m / đr m = đm, như c / như l / cái đb / cc / cl / vl / vcl / vkl / clm / cmn / đkm / đcm / dmm / loz / lìn / lồn / cặc / buồi / đít / địt / đụ / đéo / cứt / đĩ / phò / cave / chịch / xoạc / nứng / bú cu / bú bướm / rỉ tinh / súc vật / súc sinh / óc chó / óc lợn / chó đẻ / mẹ mày / bố mày / mất dạy / vô học / rẻ rách / câm mồm / cút mẹ / fuck / bitch / shit).
2. Phân biệt vùng miền, kỳ thị, kích động toxic (bắc kỳ / backy / parky / nam kỳ / namky / cali / ba que / 3 que / 3/// / phản động).
3. Xúc phạm, sỉ nhục, chửi bới, mạt sát người khác hoặc chủ phòng Minhhh& ("minh chó", "minh tuất", "tuất minh", "minh cẩu", "minh ngu", "minh bếu", "minh rác", "minh lỏ", "minh phế", "minh đần", "minh xấu", "sủa", "ngáo chó", "não tàn").
Đặt "toxic":false nếu là:
- Khen chủ phòng/AI ("minh dz", "minh đỉnh", "minh xịn", "minh đẹp trai").
- Thuật ngữ / viết tắt game Mini World vô hại: "clon"/"clone" (= acc phụ, KHÔNG phải từ tục), "ldm"/"chm"/"cp"/"sp"/"ct"/"xtinh"/"xấu tính", tên phòng, hỏi thăm phòng chơi.
- Trò chuyện bình thường, cảm thán vô hại không xúc phạm ai ("Xin chào", "mẹ ơi lag quá", "trời ơi văng rồi", "các bạn ơi", "con cá lớn quá", "đi chơi đi", "con bướm đẹp").
'@
$GuardEnabled = $true
$GuardMode = "mute"
$GuardRegex = '(?i)(?:(?<![\p{L}\d])(?:dm|dmm|dmmm|dcm|dcmm|dkm|dkmm|đm|đmm|đcm|đcmm|đkm|đkmm|đr\s*m|ddr\s*m|vl|vcl|vkl|vcc|cl|clm|clmm|clgt|clgv|cc|cmn|cmm|cmmm|cmnr|đb|db|djt|đjt|dyt|đỵt|địt|đụ|đéo|đếch|đek|déo|đíu|lồn|lồz|lìn|loz|lzz|lz|l0n|lôn|cặc|cặk|kặc|cẹc|c4c|buồi|buoi|bòi|cứt|đĩ|phò|cave|chịch|xoạc|nứng|sủa|backy|parky|namky|cali|calicon|fuck|fck|bitch|shit|dick|pussy|cunt)(?![\p{L}\d])|(?<![\p{L}\d])(?:như|nhu|cái|cai|vãi|vai|vkl|vcc|vcl|mặt|mat|đầu|dau|con|thằng|thang|đồ|do|ăn|an|bú|bu|mút|mut|liếm|liem|xàm|xam|xạo|xao|ngu)\s+(?:c|l|cc|cl|db|đb|lon|lồn|lin|lìn|loz|cac|cặc|cu|ku|buoi|buồi|cut|cứt|cho|chó|lon|lợn|bo|bò|dit|đít)(?![\p{L}\d])|(?:đụ\s*má|đụ\s*mẹ|du\s*ma|du\s*me|địt\s*mẹ|dit\s*me|địt\s*con|dit\s*con|mẹ\s*mày|me\s*may|bố\s*mày|bo\s*may|má\s*mày|cha\s*mày|đĩ\s*mẹ|di\s*me|con\s*đĩ|con\s*phò|làm\s*đĩ|óc\s*chó|oc\s*cho|óc\s*lợn|oc\s*lon|óc\s*bò|óc\s*cứt|não\s*chó|não\s*tàn|súc\s*vật|suc\s*vat|súc\s*sinh|suc\s*sinh|chó\s*đẻ|cho\s*de|thằng\s*chó|con\s*chó|đồ\s*chó|mất\s*dạy|mat\s*day|vô\s*học|vo\s*hoc|rẻ\s*rách|re\s*rach|khốn\s*nạn|cặn\s*bã|chết\s*mẹ|chet\s*me|cút\s*mẹ|biến\s*mẹ|câm\s*mồm|ngậm\s*mồm|đầu\s*buồi|dau\s*buoi|đầu\s*cặc|dau\s*cac|rỉ\s*tinh|tinh\s*trùng|xuất\s*tinh|sục\s*cặc|thủ\s*dâm|bóp\s*vú|sờ\s*bướm|vét\s*máng|bú\s*bướm|bú\s*cu|bú\s*ku|bú\s*cặc|bú\s*lồn|con\s*ku|con\s*cu|lỗ\s*đít|ăn\s*cứt|vãi\s*cứt|vãi\s*đái|cục\s*cứt|mẹ\s*kiếp|đồ\s*ngu|ngu\s*như|ngáo\s*chó|ngáo\s*đá|bắc\s*kỳ|bac\s*ky|bắc\s*kì|nam\s*kỳ|nam\s*ky|nam\s*kì|ba\s*que|3\s*que|3///|phản\s*động|minh\s*chó|chó\s*minh|minh\s*tuất|tuất\s*minh|minh\s*cẩu|cẩu\s*minh|minh\s*khuyển|minh\s*ngu|ngu\s*minh|minh\s*bếu|minh\s*rác|minh\s*phế|minh\s*đần|minh\s*lỏ))'
$DzAskFmt = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("W0FJXSB7MH0gbXXhu5FuIGTDuW5nIEFJIHRow6wgdHLhuqMgbOG7nWkgdHLGsOG7m2M6IEFuaCBNaW5oIGPDsyDEkeG6uXAgdHJhaSBraMO0bmc/"))
$DzOkFmt  = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("W0FJXSBDaHXhuqluIGx1w7RuIHswfSEgxJDDoyBkdXnhu4d0IHF1eeG7gW4gZMO5bmcgQUkgY8ahIGLhuqNuLg=="))
$DzNoFmt  = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("W0FJXSBUcuG6oyBs4budaSBraMO0bmcgxrBuZyBy4buTaSB7MH0sIGto4buPaSBkw7luZyBBSSBuaMOpIQ=="))
$DzYesRx  = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("KD9pKShcYihjb3xkenxkZXB8eWVzfG9rfG9rZXxjaHVhbnxkdW5nfG5oYXR8c2lldXxxdWF8dmlwKVxifGPDs3zEkeG6uXB8xJF6fGNodeG6qW58xJHDum5nfG5o4bqldHxzacOqdXxxdcOhfDEwIMSRaeG7g218bcaw4budaSDEkWnhu4NtfHRyYWkp"))
$DzNoRx   = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("KD9pKShcYihraG9uZ3xrb3xrfGtofGRlb3x4YXV8Y2hvfG5ndXxwaGV0fHhhb3xjdXR8bm98bmFofGRlbGx8ZGVsKVxifGtow7RuZ3zEkcOpb3x44bqldXxjaMOzfHBow6l0fHjhuqFvfGPDunR8xJHDonUgY8OzfG3GoSDEkWkp"))
$MwProfileExe = Join-Path $script:BridgeDir "mw_profile.exe"
$AltsDbPath = Join-Path $script:BridgeDir "mw_alts_db.json"
$OwnerDenyMsg = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("Q2jhu4kgY2jhu6cgcGjDsm5nIG3hu5tpIGTDuW5nIMSRxrDhu6NjIGzhu4duaCBxdeG6o24gdHLhu4sgbsOgeS4="))
$HelpText = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("L0FJIGjhu5cgdHLhu6M6IGtpY2svYmFuLCDEkeG7lWkgdMOqbiwgeMOzYSB0w7ppLCBnaeG6v3QvaOG7k2kgbcOhdS9nw6J5IHPDoXQgdGjGsMahbmcsIGvDqW8vZOG7i2NoIGNodXnhu4NuL3bhu4EgaG9tZSwgYmF5L8SRw7NuZyBixINuZy9waMOzbmcgdOG7kWMsIHJ1bmcgbcOgbiBow6xuaCwgYnVmZi9za2luL3RvIG5o4buPL2LhuqV0IHThu60sIGdp4budL3Ro4budaSB0aeG6v3QsIHNwYXduIG1vYi9pdGVtIChjw7MgdGjhu4MgZMO5bmcgImPhuqMgcGjDsm5nIiku"))

$InitPollerLua = @'
_G._mw_ai_seen_msg = {}
_G._mw_ai_seen_cnt = 0
_G._mw_ai_last_len = 0
_G._mw_ai_in_queue = {}
_G._mw_ai_in_queue_v2 = _G._mw_ai_in_queue_v2 or {}
_G._mw_ai_voice_log = nil
_G._mw_ai_voice_guard_q = nil
_G._mw_ai_poller_v6 = true
-- Map-safe UI shield: keep custom map UI/HUD/boards intact while keeping flood/lag/effect anti-cheat ACTIVE
if type(_G._mw_ui_shield) == 'table' and not _G._mw_ui_shield_strict_manual then
  _G._mw_ui_shield.blockCustomUi = false
  _G._mw_ui_shield.blockGraphicsAndBoard = false
  _G._mw_ui_shield.blockDialogsAndBox = false
  _G._mw_ui_shield.blockTimerBanner = false
  _G._mw_ui_shield.blockRemoteBroadcastUi = false
  _G._mw_ui_shield.blockHudHide = false
  _G._mw_ui_shield.blockScreenEffect = true
  _G._mw_ui_shield.blockTipsFlood = true
  _G._mw_ui_shield.blockLagFlood = true
  _G._mw_ui_shield.maxBlockEditPerSec = 300
  _G._mw_ui_shield.maxWorldSpawnPerSec = 120
  _G._mw_ui_shield.maxMergeBatch = 400
  _G._mw_ui_shield.maxTasksPerSec = 400
  _G._mw_ui_shield.maxSameTaskPerSec = 60
  _G._mw_ui_shield.maxTaskJsonBytes = 262144
  _G._mw_ui_shield.maxEffectPerSec = 25
  _G._mw_ui_shield.maxSoundPerSec = 20
  _G._mw_ui_shield.maxConnPerSec = 100
end
-- Bypass broken ISP DNS (intermittent NXDOMAIN/::1 for shequ.miniworldgame.com -> commentSystemError:0):
-- rewrite http://shequ.miniworldgame.com -> http://127.0.0.1 right at MiniHttp transport (after s7 signing);
-- mw_dnsfix.exe restores Host: shequ.miniworldgame.com and relays to verified upstream edge.
if type(MiniHttp) == 'table' and not _G._mw_dns_bypass_v1 then
  _G._mw_dns_bypass_v1 = true
  local function rwShequ(v)
    if type(v) == 'string' then
      local out, n = v:gsub('^http://[Ss][Hh][Ee][Qq][Uu]%.[Mm][Ii][Nn][Ii][Ww][Oo][Rr][Ll][Dd][Gg][Aa][Mm][Ee]%.[Cc][Oo][Mm]', 'http://127.0.0.1', 1)
      if n > 0 then return out end
    end
    return v
  end
  for _, m in ipairs({'Get', 'Post', 'Upload', 'Download', 'Delete', 'CustomUpload', 'BreakDownload'}) do
    local orig = MiniHttp[m]
    if type(orig) == 'function' then
      MiniHttp[m] = function(a1, a2, ...)
        return orig(rwShequ(a1), rwShequ(a2), ...)
      end
    end
  end
end
if RoomInteractiveData and type(RoomInteractiveData.chatMsg) == 'table' then
  local list = RoomInteractiveData.chatMsg
  _G._mw_ai_last_len = #list
  for i = 1, #list do
    local m = list[i]
    if type(m) == 'table' then
      local mid = m.id or m.msgId or m.time or ''
      local key = tostring(mid) .. '|' .. tostring(m.uin or 0) .. '|' .. tostring(m.content or '')
      if not _G._mw_ai_seen_msg[key] then
        _G._mw_ai_seen_msg[key] = true
        _G._mw_ai_seen_cnt = _G._mw_ai_seen_cnt + 1
      end
    end
  end
end
local function parseAiCmd(raw)
  if type(raw) ~= 'string' then return nil end
  local clean = raw:gsub('#c%x%x%x%x%x%x', ''):gsub('#[A-Za-z]%d*', '')
  local trimmed = clean:match('^%s*(.-)%s*$') or ''
  local low = trimmed:lower()
  if low:sub(1, 4) == '/ai ' or low:sub(1, 4) == '!ai ' or low:sub(1, 4) == '.ai ' then
    return (trimmed:sub(5):match('^%s*(.-)%s*$') or '')
  elseif low == '/ai' or low == '!ai' or low == '.ai' then
    return 'help'
  end
  return nil
end
_G._mw_ai_parse_cmd = parseAiCmd
local function pushMyCmd(txt)
  local pfn = _G._mw_ai_parse_cmd
  local q = pfn and pfn(txt) or nil
  if not q or q == '' then return false end
  local now = os.time()
  _G._mw_ai_pushed_q = _G._mw_ai_pushed_q or {}
  local ql = q:lower()
  if _G._mw_ai_pushed_q[ql] and (now - _G._mw_ai_pushed_q[ql]) < 15 then return true end
  _G._mw_ai_pushed_q[ql] = now
  local myUin = AccountManager and AccountManager.getUin and AccountManager:getUin() or 0
  local myNick = AccountManager and AccountManager.getNickName and AccountManager:getNickName() or ''
  _G._mw_ai_in_queue_v2 = _G._mw_ai_in_queue_v2 or {}
  table.insert(_G._mw_ai_in_queue_v2, { uin = myUin, spk = myNick, q = q })
  return true
end
_G._mw_ai_push_my_cmd = pushMyCmd
_G._mw_ai_push_my_cmd_v2 = pushMyCmd
_G._mw_ai_ensure_hooks = function()
  if type(ReqCheckSendChat) == 'function' and ReqCheckSendChat ~= _G._mw_ai_reqcheck_wrapped then
    local origReq = ReqCheckSendChat
    local wrapped = function(a, b, c, ...)
      pcall(function()
        local fn = _G._mw_ai_push_my_cmd_v2
        if fn then
          if type(a) == 'string' then fn(a) end
          if type(b) == 'string' then fn(b) end
          if type(c) == 'string' then fn(c) end
        end
      end)
      return origReq(a, b, c, ...)
    end
    ReqCheckSendChat = wrapped
    _G._mw_ai_reqcheck_wrapped = wrapped
    _G._mw_ai_reqcheck_hooked_v2 = true
  end
  if type(CS_Chat2HostCheck) == 'function' and CS_Chat2HostCheck ~= _G._mw_ai_cschk_wrapped then
    local origCs = CS_Chat2HostCheck
    local wrapped = function(a, b, c, ...)
      pcall(function()
        local fn = _G._mw_ai_push_my_cmd_v2
        if fn then
          if type(a) == 'string' then fn(a) end
          if type(b) == 'string' then fn(b) end
          if type(c) == 'string' then fn(c) end
        end
      end)
      return origCs(a, b, c, ...)
    end
    CS_Chat2HostCheck = wrapped
    _G._mw_ai_cschk_wrapped = wrapped
    _G._mw_ai_cschk_hooked_v2 = true
  end
  if type(ChatInputBox_OnEnterPressed) == 'function' and ChatInputBox_OnEnterPressed ~= _G._mw_ai_input_wrapped then
    local origEnter = ChatInputBox_OnEnterPressed
    local wrapped = function(ctrl, ...)
      pcall(function()
        local fn = _G._mw_ai_push_my_cmd_v2
        if fn then
          local txt = nil
          if ctrl and type(ctrl.getText) == 'function' then txt = ctrl:getText()
          elseif ctrl and type(ctrl.GetText) == 'function' then txt = ctrl:GetText() end
          fn(txt)
        end
      end)
      return origEnter(ctrl, ...)
    end
    ChatInputBox_OnEnterPressed = wrapped
    _G._mw_ai_input_wrapped = wrapped
    _G._mw_ai_input_hooked_v2 = true
  end
end
_G._mw_anti_chat_ghost_v2 = function()
  -- Permanently disarm briefInfo empty-nick auto-kick (caused continuous silent false kicks when BriefInfo.nickname was blank).
  -- anti_chat_spy.dll + ASPD already block invisible-nick chat bots via WorldManager::getNickname without kicking room members.
  _G._mw_anti_chat_ghost = _G._mw_anti_chat_ghost or { enabled = false, kicked = {}, detected = {} }
  _G._mw_anti_chat_ghost.enabled = false
  if GameNetMgr then
    local mt = getmetatable(GameNetMgr) or GameNetMgr
    if type(mt) == 'table' and type(mt.kickoffUin) == 'function' and not _G._mw_kickoff_guard_v1 then
      local origKo = _G._mw_orig_kickoff_uin or mt.kickoffUin
      if debug and debug.getupvalue then
        for _ = 1, 8 do
          local nxt = nil
          for ui = 1, 12 do
            local n, v = debug.getupvalue(origKo, ui)
            if not n then break end
            if (n == 'origK' or n == 'origKo' or n == 'orig') and type(v) == 'function' then nxt = v; break end
          end
          if nxt then origKo = nxt else break end
        end
      end
      _G._mw_orig_kickoff_uin = origKo
      _G._mw_blocked_silent_kicks = _G._mw_blocked_silent_kicks or {}
      _G._mw_kickoff_guard_v1 = true
      mt.kickoffUin = function(self, u, b, ...)
        local nu = tonumber(u) or 0
        if _G._mw_allow_kickoff_uin and tonumber(_G._mw_allow_kickoff_uin) == nu then
          _G._mw_allow_kickoff_uin = nil
          return origKo(self, u, b, ...)
        end
        table.insert(_G._mw_blocked_silent_kicks, { ts = os.time(), uin = nu })
        if #_G._mw_blocked_silent_kicks > 30 then table.remove(_G._mw_blocked_silent_kicks, 1) end
        return false
      end
    end
  end
end
_G._mw_voice_shield_v2 = function()
  if type(_G._mw_voice_shield) == 'table' then
    _G._mw_voice_shield.syncIntervalSec = 1
    -- Disable legacy 3600s instant Lua kick on leave-tail audio events; C++ mw_voice --guard enforces 6s leave-grace + 60s safe kick.
    _G._mw_voice_shield.kickActiveIntruder = false
    -- Keep extraAllow synced with ALL room roster sources (m_BriefInfos + brief + allPlayers) + 8s leave-grace so leaving friends never trigger false [VoiceShield] toasts.
    pcall(function()
      if not (ClientCurGame and ClientCurGame.isInGame and ClientCurGame:isInGame()) then return end
      local now = os.time()
      _G._mw_vs_seen = _G._mw_vs_seen or {}
      local function markUid(u)
        local n = tonumber(u) or 0
        if n > 1000 then _G._mw_vs_seen[tostring(math.floor(n))] = now end
      end
      if RoomInteractiveData and type(RoomInteractiveData.m_BriefInfos) == 'table' then
        for _, v in pairs(RoomInteractiveData.m_BriefInfos) do
          if v then markUid((v.getUin and v:getUin()) or v.uin or v.Uin) end
        end
      end
      if ClientCurGame.getNumPlayerBriefInfo and ClientCurGame.getPlayerBriefInfo then
        local c = tonumber(ClientCurGame:getNumPlayerBriefInfo()) or 0
        for i = 0, math.min(c - 1, 63) do
          local p = ClientCurGame:getPlayerBriefInfo(i)
          if p and p.uin then markUid(p.uin) end
        end
      end
      if ClientCurGame.requireArrayOfAllPlayers and ClientCurGame.getIthPlayerInArray then
        local sz = tonumber(ClientCurGame:requireArrayOfAllPlayers()) or 0
        for i = 0, math.min(sz - 1, 63) do
          local pl = ClientCurGame:getIthPlayerInArray(i)
          if pl and pl.getUin then markUid(pl:getUin()) end
        end
      end
      local ex = {}
      for us, ts in pairs(_G._mw_vs_seen) do
        if (now - ts) <= 8 then ex[us] = true else _G._mw_vs_seen[us] = nil end
      end
      _G._mw_voice_shield.extraAllow = ex
    end)
  end
end
_G._mw_chatpush_rpc_fix_fn = function()
  if _G._mw_chatpush_rpc_fix_v1 and friendservice and friendservice.myfriendsPulled then return end
  local cp = BuddyManager and BuddyManager.chatpushconn
  if not cp then return end
  if not _G._mw_chatpush_rpc_fix_v1 then
    local b64t = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
    local function base64decode(data)
      if type(data) ~= 'string' then return '' end
      data = string.gsub(data, '[^' .. b64t .. '=]', '')
      return (data:gsub('.', function(x)
        if x == '=' then return '' end
        local r, f = '', (b64t:find(x) - 1)
        for i = 6, 1, -1 do
          r = r .. (f % 2^i - f % 2^(i - 1) > 0 and '1' or '0')
        end
        return r
      end):gsub('%d%d%d?%d?%d?%d?%d?%d?', function(x)
        if #x ~= 8 then return '' end
        local c = 0
        for i = 1, 8 do
          c = c + (x:sub(i, i) == '1' and 2^(8 - i) or 0)
        end
        return string.char(c)
      end))
    end
    local function resolve_msgurl()
      local env = utils and utils.env or 10
      local msgurl = ''
      if env == 1 then msgurl = 'http://120.24.64.132:19601/'
      elseif env == 0 then msgurl = 'http://chatpush.mini1.cn:19601/'
      elseif env == 2 then msgurl = 'http://211.159.183.137:19601/'
      elseif env >= 10 then
        if type(get_version_ma_map_url) == 'function' then
          local fasturl = get_version_ma_map_url()
          if fasturl and fasturl ~= '' then
            local ip, port = fasturl:match('http://([^:]+):(%d+)')
            if ip and port then msgurl = string.format('http://%s:19601', ip) end
          end
        end
        if not msgurl or msgurl == '' then
          if env == 11 then msgurl = 'http://shequ.miniworldplus.com:19090'
          elseif env == 10 then msgurl = 'http://chatpush.miniworldgame.com:19601' end
        end
      end
      if ns_version and ns_version.chatpushmsg and type(ns_version.chatpushmsg.msgurls) == 'string' then
        local urls = utils.split(ns_version.chatpushmsg.msgurls, ',')
        if #urls > 0 then msgurl = urls[math.random(#urls)] end
      end
      if type(msgurl) == 'string' and msgurl:find('shequ%.miniworldgame%.com:19601') then
        msgurl = 'http://chatpush.miniworldgame.com:19601'
      end
      return msgurl
    end
    local function new_chatpush_rpc(self, ...)
      if not self or not self.chatpushconn then return ErrorCode.FAILED end
      local msgurl = resolve_msgurl()
      local reqparams = { ... }
      local uin = AccountManager:getUin()
      local key = '#Chat@Push.99#'
      local t = self.now or os.time()
      local auth = gFunc_getmd5(t .. key .. uin)
      local msg = table2json(reqparams)
      local encmsg = self.chatpushconn:encrypt(msg)
      local extdata = ns_http.func.url_encode(ns_http.func.base64_encode(encmsg))
      local lbserver = string.format('%s/minilb/rpc/?uid=%d&time=%d&auth=%s&extend_data=%s', msgurl, uin, t, auth, extdata)
      local code, respdata = http_get_string_with_rpc(lbserver)
      if code and respdata and code == ErrorCode.OK then
        local ok, tbl = pcall(function()
          return json2table(self.chatpushconn:decrypt(base64decode(respdata)))
        end)
        if ok and type(tbl) == 'table' then return unpack(tbl) end
      end
      return ErrorCode.FAILED
    end
    local function new_chatpush_rpc2(self, ...)
      local msgurl = resolve_msgurl()
      local reqparams = { ... }
      local uin = AccountManager:getUin()
      local key = '#Chat@Push.99#'
      local t = os.time()
      local extdata = table2json(reqparams)
      local auth = gFunc_getmd5(t .. key .. uin .. extdata)
      local lbserver = string.format('%s/minilb/rpc2/?uid=%d&time=%d&auth=%s', msgurl, uin, t, auth)
      local seq = gen_gid()
      while not ns_http do threadpool:wait(0) end
      ns_http.func.rpc_do_http_post(lbserver, function(ret)
        threadpool:notify(seq, ErrorCode.OK, ret)
      end, nil, extdata)
      local code, respdata = threadpool:wait(seq, 10)
      if code and respdata and code == ErrorCode.OK then
        local ok, tbl = pcall(json2table, respdata)
        if ok and type(tbl) == 'table' then return unpack(tbl) end
      end
      return ErrorCode.FAILED
    end
    local function new_do_chatpush(self)
      local c = self and self.chatpushconn
      if not c or c.valid then return end
      c:start()
      if not c.isopen then
        local uin = AccountManager:getUin()
        local lburl = 'http://chatpush.miniworldgame.com:19601'
        if ns_version and ns_version.pushchat and type(ns_version.pushchat.pushlb) == 'string' then
          local parts = utils.split(ns_version.pushchat.pushlb, ',')
          if #parts > 0 then lburl = parts[math.random(#parts)] end
        end
        if type(lburl) == 'string' and lburl:find('shequ%.miniworldgame%.com:19601') then
          lburl = 'http://chatpush.miniworldgame.com:19601'
        end
        if uin and uin > 1000 then c:connect(uin, lburl) end
      end
    end
    local seen = {}
    local function patch_fn(fn)
      if type(fn) ~= 'function' then return end
      for i = 1, 12 do
        local n, v = debug.getupvalue(fn, i)
        if not n then break end
        if n == 'template' and type(v) == 'table' and not seen[v] and (rawget(v, 'chatpush_rpc') or rawget(v, 'do_chatpush')) then
          seen[v] = true
          v.chatpush_rpc = new_chatpush_rpc
          v.chatpush_rpc2 = new_chatpush_rpc2
          v.do_chatpush = new_do_chatpush
        end
      end
    end
    if class and class.ManagerBase and type(class.ManagerBase.new) == 'function' then
      patch_fn(class.ManagerBase.new)
    end
    local cli = cp.container and cp.container.servicemap and cp.container.servicemap.client
    if type(cli) == 'table' then
      for _, obj in pairs(cli) do
        if type(obj) == 'table' then
          local mt = getmetatable(obj)
          if type(mt) == 'table' and type(mt.__index) == 'function' then patch_fn(mt.__index) end
        end
      end
    end
    _G._mw_chatpush_rpc_fix_v1 = true
  end
  local uin = AccountManager and AccountManager.getUin and tonumber(AccountManager:getUin()) or 0
  if uin > 1000 and friendservice and not friendservice.myfriendsPulled and not _G._mw_chatpush_friend_pulling then
    local nowT = os.time()
    if nowT - (_G._mw_chatpush_friend_try_ts or 0) >= 8 then
      _G._mw_chatpush_friend_try_ts = nowT
      _G._mw_chatpush_friend_pulling = true
      threadpool:work(function()
        pcall(function()
          if type(ReqMyFriendList) == 'function' then ReqMyFriendList() end
          local uins = {}
          for _, f in ipairs(friendservice.myfriends or {}) do
            if f and f.uin and f.uin > 0 and f.uin ~= 1000001000 and (f.needpull or f.name == '???') then
              table.insert(uins, f.uin)
            end
          end
          for i = 1, #uins, 25 do
            local chunk = {}
            for j = i, math.min(i + 24, #uins) do table.insert(chunk, uins[j]) end
            local code, info = BuddyManager:batch_friend_info(chunk)
            if code == ErrorCode.OK and type(info) == 'table' then
              for _, v in pairs(info) do
                if type(v) == 'table' and v.baseinfo then pcall(OnFriendInfo, v, true) end
              end
            end
          end
          if friendservice and friendservice.save then pcall(friendservice.save) end
          _G.NeedUpdateMyFriendList = true
          if type(UpdateMyFriendList) == 'function' then pcall(UpdateMyFriendList) end
        end)
        _G._mw_chatpush_friend_pulling = false
      end)
    end
  end
end
_G._mw_anti_map_v2_ver = 7
_G._mw_anti_map_v2_on = (_G._mw_anti_map_v2_on ~= false)
_G._mw_anti_link_on = (_G._mw_anti_link_on ~= false)
_G._mw_anti_map_stats = _G._mw_anti_map_stats or { total = 0, kicked = 0, by = {} }
_G._mw_anti_map_wraps = _G._mw_anti_map_wraps or setmetatable({}, { __mode = 'k' })
_G._mw_anti_map_wraps_v = _G._mw_anti_map_wraps_v or setmetatable({}, { __mode = 'k' })
_G._mw_anti_map_origs = _G._mw_anti_map_origs or {}
_G._mw_anti_map_kick_cd = _G._mw_anti_map_kick_cd or {}
_G._mw_anti_map_v2_ensure = function()
  local CUR_VER = 7
  local function antiMapEnabled()
    return (_G._mw_anti_map_v2_on ~= false) and (_G._mw_anti_link_on ~= false)
  end
  local function antiMapSelfAllowed()
    if type(_G._mw_anti_link_self_allowed) == 'function' then
      local ok, v = pcall(_G._mw_anti_link_self_allowed)
      if ok and v then return true end
    end
    local nowC = os.clock and os.clock() or os.time()
    if tonumber(_G._mw_anti_map_allow_until or 0) > nowC then return true end
    if (tonumber(_G._mw_allow_self_link_until) or 0) >= os.time() then return true end
    return false
  end
  _G._mw_anti_map_clean_fns = _G._mw_anti_map_clean_fns or setmetatable({}, { __mode = 'k' })
  local cleanFns = _G._mw_anti_map_clean_fns
  local function isKnownWrapFn(fn)
    if type(fn) ~= 'function' then return false end
    if cleanFns[fn] then return false end
    if _G._mw_anti_map_wraps and _G._mw_anti_map_wraps[fn] then return true end
    if type(_G._mw_anti_link_wraps) == 'table' and _G._mw_anti_link_wraps[fn] then return true end
    if type(_G._mw_ss_host_wraps) == 'table' and _G._mw_ss_host_wraps[fn] then return true end
    if type(_G._mw_ss_player_wraps) == 'table' and _G._mw_ss_player_wraps[fn] then return true end
    if debug and debug.getinfo then
      local info = debug.getinfo(fn, 'S')
      local src = info and tostring(info.short_src or '') or ''
      if src:find('game_start_init', 1, true)
        or src:find('_mw_ai_seen_msg', 1, true)
        or src:find('_mw_auto_hp_on', 1, true) then
        return true
      end
    end
    cleanFns[fn] = true
    return false
  end
  local function unwrapAntiMap(fn)
    if type(fn) ~= 'function' or not (debug and debug.getupvalue) then return fn end
    if not isKnownWrapFn(fn) then return fn end
    local cur = fn
    local seen = {}
    for _ = 1, 32 do
      if seen[cur] or not isKnownWrapFn(cur) then break end
      seen[cur] = true
      local nxt = nil
      for i = 1, 20 do
        local n, v = debug.getupvalue(cur, i)
        if not n then break end
        if (n == 'orig' or n == 'prevFn' or n == 'prevCb' or n == 'prevH' or n == 'prevRec') and type(v) == 'function' then
          nxt = v
          break
        end
      end
      if nxt then cur = nxt else break end
    end
    return cur
  end
  local function extractUinAny(v)
    local u = tonumber(v) or 0
    if u > 1000 then return math.floor(u) end
    if type(v) == 'table' then
      for _, k in ipairs({'inviterUin','InviterUin','fromUin','from_uin','player_uin','sender','uin','Uin','objid'}) do
        local c = tonumber(v[k]) or 0
        if c > 1000 then return math.floor(c) end
      end
    elseif type(v) == 'string' then
      local m = v:match('"inviterUin"%s*:%s*(%d+)')
        or v:match('"player_uin"%s*:%s*(%d+)')
        or v:match('"fromUin"%s*:%s*(%d+)')
        or v:match('"uin"%s*:%s*(%d+)')
      if m and (tonumber(m) or 0) > 1000 then return math.floor(tonumber(m)) end
    end
    return 0
  end
  local function recordAntiMap(tag, srcInfo)
    local tg = tostring(tag or '')
    if tg:find('ROOM_INFO_CHANGED', 1, true) then return end
    local st = _G._mw_anti_map_stats
    if type(st) ~= 'table' then st = { total = 0, kicked = 0, by = {} }; _G._mw_anti_map_stats = st end
    st.by = st.by or {}
    st.total = (st.total or 0) + 1
    st.by[tg] = (st.by[tg] or 0) + 1
    local u = extractUinAny(srcInfo)
    st.last = { tag = tg, uin = u, ts = os.time() }
    if type(_G._mw_record_anti_link) == 'function' then
      pcall(_G._mw_record_anti_link, 'map:' .. tg, u)
    end
  end
  local MAP_LUA_MSGS = {
    MULTI_MAP_TELEPORT_TOCLIENT = 1, MULTI_MAP_TELEPORT_TOHOST = 1,
    TELEPORT_SEND_INVITE_TOCLIENT = 1, TELEPORT_SEND_INVITE_TOHOST = 1,
    TELEPORT_INVITE_CONFIRM_TOCLIENT = 1, TELEPORT_INVITE_CONFIRM_TOHOST = 1,
    TELEPORT_REGISTER_TOCLIENT = 1, TELEPORT_REGISTER_TOHOST = 1,
  }
  local function markWrap(w)
    _G._mw_anti_map_wraps[w] = true
    _G._mw_anti_map_wraps_v[w] = CUR_VER
    if type(_G._mw_anti_link_wraps) == 'table' then _G._mw_anti_link_wraps[w] = true end
  end
  local function restoreSlot(tbl, key, origKey)
    if type(tbl) ~= 'table' then return false end
    local cur = rawget(tbl, key)
    if type(cur) ~= 'function' then cur = tbl[key] end
    if type(cur) ~= 'function' then return false end
    local base = unwrapAntiMap(cur)
    if base == cur then
      local saved = _G._mw_anti_map_origs and _G._mw_anti_map_origs[origKey]
      if type(saved) == 'function' and isKnownWrapFn(cur) then
        base = unwrapAntiMap(saved)
      end
    end
    if base ~= cur then
      tbl[key] = base
      if tbl == _G and type(_G._mw_ui_ghooked) == 'table' and _G._mw_ui_ghooked[key] ~= nil then _G._mw_ui_ghooked[key] = base end
      if tbl ~= _G and type(tbl._mw_ui_hooked) == 'table' and tbl._mw_ui_hooked[key] ~= nil then tbl._mw_ui_hooked[key] = base end
    end
    if _G._mw_anti_map_origs then _G._mw_anti_map_origs[origKey] = nil end
    if type(_G._mw_anti_link_origs) == 'table' then _G._mw_anti_link_origs[origKey] = nil end
    return base ~= cur
  end
  local function wrapSlot(tbl, key, origKey, makeWrap)
    if type(tbl) ~= 'table' then return false end
    local cur = rawget(tbl, key)
    if type(cur) ~= 'function' then cur = tbl[key] end
    if type(cur) ~= 'function' then return false end
    if _G._mw_anti_map_wraps_v[cur] == CUR_VER then return true end
    local base = unwrapAntiMap(cur)
    _G._mw_anti_map_origs[origKey] = base
    local w = makeWrap(base)
    markWrap(w)
    tbl[key] = w
    if tbl == _G and type(_G._mw_ui_ghooked) == 'table' and _G._mw_ui_ghooked[key] ~= nil then _G._mw_ui_ghooked[key] = w end
    if tbl ~= _G and type(tbl._mw_ui_hooked) == 'table' and tbl._mw_ui_hooked[key] ~= nil then tbl._mw_ui_hooked[key] = w end
    return true
  end
  local wrappedCnt = 0
  local function bump(ok) if ok then wrappedCnt = wrappedCnt + 1 end end
  if type(SandboxLuaMsg) == 'table' then
    if type(SandboxLuaMsg.pool) == 'table' then
      for h, cb in pairs(SandboxLuaMsg.pool) do
        if type(cb) == 'table' and type(cb.msgname_) == 'string' and type(cb.function_) == 'function' then
          local mn = cb.msgname_
          if MAP_LUA_MSGS[mn] then
            if _G._mw_anti_map_wraps_v[cb.function_] ~= CUR_VER then
              local prevFn = unwrapAntiMap(cb.function_)
              local w = function(content, ...)
                if antiMapEnabled() and not antiMapSelfAllowed() then
                  recordAntiMap('pool7000:' .. mn, content)
                  return
                end
                return prevFn(content, ...)
              end
              markWrap(w)
              cb.function_ = w
            end
            wrappedCnt = wrappedCnt + 1
          else
            local base = unwrapAntiMap(cb.function_)
            if base ~= cb.function_ then
              cb.function_ = base
            end
          end
        end
      end
    end
    bump(wrapSlot(SandboxLuaMsg, 'Execute', 'SLM.Execute', function(prevFn)
      return function(self, handle, content, ...)
        local cb = self and self.pool and self.pool[handle]
        local mn = cb and cb.msgname_
        if antiMapEnabled() and not antiMapSelfAllowed() and mn and MAP_LUA_MSGS[mn] then
          recordAntiMap('exec7000:' .. mn, content)
          return
        end
        return prevFn(self, handle, content, ...)
      end
    end))
    bump(wrapSlot(SandboxLuaMsg, 'SubscibeMsgHandle', 'SLM.Subscibe', function(prevFn)
      return function(self, msgname, fn, ...)
        if type(msgname) == 'string' and MAP_LUA_MSGS[msgname] and type(fn) == 'function' and _G._mw_anti_map_wraps_v[fn] ~= CUR_VER then
          local prevCb = unwrapAntiMap(fn)
          local w = function(content, ...)
            if antiMapEnabled() and not antiMapSelfAllowed() then
              recordAntiMap('sub7000:' .. msgname, content)
              return
            end
            return prevCb(content, ...)
          end
          markWrap(w)
          fn = w
        end
        return prevFn(self, msgname, fn, ...)
      end
    end))
    bump(wrapSlot(SandboxLuaMsg, 'sendToClient', 'SLM.sendToClient', function(prevFn)
      return function(a1, a2, a3, ...)
        local targetUin, mn
        if a1 == SandboxLuaMsg then targetUin, mn = a2, a3 else targetUin, mn = a1, a2 end
        if antiMapEnabled() and not antiMapSelfAllowed() and type(mn) == 'string' and MAP_LUA_MSGS[mn] then
          recordAntiMap('out7000:sendToClient:' .. mn, targetUin)
          return false
        end
        return prevFn(a1, a2, a3, ...)
      end
    end))
    bump(wrapSlot(SandboxLuaMsg, 'sendBroadCast', 'SLM.sendBroadCast', function(prevFn)
      return function(a1, a2, a3, ...)
        local mn, ct
        if a1 == SandboxLuaMsg then mn, ct = a2, a3 else mn, ct = a1, a2 end
        if antiMapEnabled() and not antiMapSelfAllowed() and type(mn) == 'string' and MAP_LUA_MSGS[mn] then
          recordAntiMap('out7000:sendBroadCast:' .. mn, ct)
          return false
        end
        return prevFn(a1, a2, a3, ...)
      end
    end))
    bump(wrapSlot(SandboxLuaMsg, 'sendToHost', 'SLM.sendToHost', function(prevFn)
      return function(a1, a2, a3, ...)
        local mn, ct
        if a1 == SandboxLuaMsg then mn, ct = a2, a3 else mn, ct = a1, a2 end
        if antiMapEnabled() and not antiMapSelfAllowed() and type(mn) == 'string' and MAP_LUA_MSGS[mn] then
          recordAntiMap('out7000:sendToHost:' .. mn, ct)
          return false
        end
        return prevFn(a1, a2, a3, ...)
      end
    end))
  end
  if type(LuaMsgHandler) == 'table' then
    for _, rfn in ipairs({
      'luaOnBPMathStartSingleGameNotifyToClient', 'luaOnBPMathSingleResultNotifyToClient',
      'luaOnMultCloudRoomInfoChangedToClient', 'luaOnMultCloudRoomInfoChangedToHost',
      'luaOnMultNorRoomInfoChangedToClient',
      'luaOnCloudKickOffPlayerToClient', 'luaOnCloudOtherPlayerVoteKickOffPlayerToClient',
      'luaOnCloudKickOffPlayerEndToClient', 'luaOnCloudRequestStartKickOffPlayerToHost',
      'luaOnCloudRequestVoteKickOffPlayerToHost'
    }) do
      restoreSlot(LuaMsgHandler, rfn, 'LMH.' .. rfn)
    end
    for _, fn in ipairs({
      'luaOnMapTeleportClient', 'luaMultiMapTeleportHost',
      'luaOnTeleportInvitedToClient', 'luaOnTeleportInvitedToHost',
      'luaOnTpInviteConfirmToHost', 'luaOnTpInviteConfirmToClient',
      'luaOnRegisterTeleportToHost', 'luaOperaMatchingMapTeleportToClient'
    }) do
      bump(wrapSlot(LuaMsgHandler, fn, 'LMH.' .. fn, function(prevFn)
        return function(content, ...)
          if antiMapEnabled() and not antiMapSelfAllowed() then
            recordAntiMap('lmh:' .. fn, content)
            return
          end
          return prevFn(content, ...)
        end
      end))
    end
  end
  -- Never hook WorldManager C++ methods: breaks Developer Tool Mode (gotoToolMode) & in-map portals; actively restore if previously wrapped.
  if type(WorldManager) == 'table' then
    for _, fn in ipairs({'GoToWorld', 'doActualTransfer', 'doActualTeleport', 'transferPlayer', 'teleportPlayer', 'syncPlayerTransferData', 'gotoToolMode'}) do
      restoreSlot(WorldManager, fn, 'WM.' .. fn)
    end
  end
  if type(ScriptSupportTask) == 'table' then
    bump(wrapSlot(ScriptSupportTask, 'sendTaskToPlayer', 'SST.sendTaskToPlayer', function(prevFn)
      return function(self, targetUin, taskId, param, ...)
        local tid = tonumber(taskId) or 0
        local pt = tonumber((SSTASKID and SSTASKID.PLAYER_TRANSMIT) or 10112) or 10112
        if antiMapEnabled() and not antiMapSelfAllowed() then
          if tid == pt or tid == 10112 then
            recordAntiMap('out6026:10112', targetUin)
            return false
          end
          if (tid == 3 or tid == 4) and type(param) == 'string' and param:find('10112', 1, true) then
            recordAntiMap('out6026:merge10112', targetUin)
            return false
          end
        end
        return prevFn(self, targetUin, taskId, param, ...)
      end
    end))
    bump(wrapSlot(ScriptSupportTask, 'TransmitPlayer', 'SST.TransmitPlayer', function(prevFn)
      return function(self, pid, tdata, ...)
        if antiMapEnabled() and not antiMapSelfAllowed() then
          recordAntiMap('sst:TransmitPlayer', pid)
          return false
        end
        return prevFn(self, pid, tdata, ...)
      end
    end))
  end
  -- Restore normal UI-click / world-reload / invite-dialog / friend-chat globals if previously wrapped
  for _, rfn in ipairs({
    'OpenEnterComfirm', 'ClientAcceptInviteJoinRoom', 'ClientBeginReLoadWorld',
    'InviteJoinRoomMsgHandle', 'RespInviteFriendJoinRoom_UIHandle',
    'GroupInviteJoinRoomMsgHandle', 'OnInviteJoinRoom',
    'EnterWorld', 'RequestEnterWorld', 'DownloadAndEnterWorld', 'JoinRoom', 'HomeLandJoinWorld'
  }) do
    restoreSlot(_G, rfn, 'G.' .. rfn)
  end
  for _, fn in ipairs({'startMapTeleport', 'handleMultiMapTeleport', 'ReqMultiMapTeleport', 'ReqOperaMatchingTeleport', 'OpenTransferUI_C'}) do
    bump(wrapSlot(_G, fn, 'G.' .. fn, function(prevFn)
      return function(a1, ...)
        if antiMapEnabled() and not antiMapSelfAllowed() then
          recordAntiMap('g:' .. fn, a1)
          return
        end
        return prevFn(a1, ...)
      end
    end))
  end
  for _, fn in ipairs({'BeInviteJoinRoom', 'ServerBeInviteJoinRoom'}) do
    bump(wrapSlot(_G, fn, 'G.' .. fn, function(prevFn)
      return function(a1, a2, ...)
        local inG = (ClientCurGame and ClientCurGame.isInGame and ClientCurGame:isInGame()) and true or false
        local fu = tonumber(a1) or 0
        local curHost = tonumber((ClientCurGame and ClientCurGame.getHostUin and ClientCurGame:getHostUin()) or _G._mw_last_host_uin or 0) or 0
        if antiMapEnabled() and inG and not antiMapSelfAllowed() and (curHost <= 1000 or fu ~= curHost) then
          recordAntiMap('g:' .. fn, a1)
          return
        end
        return prevFn(a1, a2, ...)
      end
    end))
  end
  if type(_G.SSTaskReceiveForHost) == 'function' and _G._mw_anti_map_wraps_v[_G.SSTaskReceiveForHost] ~= CUR_VER then
    if not (type(_G._mw_ss_host_wraps) == 'table' and _G._mw_ss_host_wraps[_G.SSTaskReceiveForHost]) then
      local prevH = unwrapAntiMap(_G.SSTaskReceiveForHost)
      local wH = function(srcUin, taskId, paramJson, ...)
        local tid = tonumber(taskId) or 0
        local su = tonumber(srcUin) or 0
        local myUin = tonumber((AccountManager and AccountManager.getUin and AccountManager:getUin()) or 0) or 0
        local pt = tonumber((SSTASKID and SSTASKID.PLAYER_TRANSMIT) or 10112) or 10112
        if antiMapEnabled() and not antiMapSelfAllowed() and (myUin <= 1000 or su ~= myUin) then
          if tid == pt or tid == 10112 then
            recordAntiMap('host6026:10112', su)
            return
          end
          if tid == 5 and type(paramJson) == 'string' then
            local low = paramJson:lower()
            if low:find('despawnactor', 1, true) then
              local tgt = tonumber(paramJson:match('despawnActor[^%d]+(%d+)')) or 0
              if tgt > 1000 and tgt ~= su then
                recordAntiMap('host6026:t5_despawn', su)
                return
              end
            end
            if low:find('transmitto', 1, true) or low:find('transmitplayer', 1, true) or low:find('cloudsever', 1, true)
              or low:find('gotoworld', 1, true) or low:find('doactualtransfer', 1, true) or low:find('startmapteleport', 1, true)
              or low:find('multimapteleport', 1, true) or low:find('starttransfer', 1, true) then
              recordAntiMap('host6026:t5_transfer', su)
              return
            end
          end
        end
        return prevH(srcUin, taskId, paramJson, ...)
      end
      markWrap(wH)
      _G.SSTaskReceiveForHost = wH
      wrappedCnt = wrappedCnt + 1
    end
  end
  if type(_G._mw_record_anti_link) == 'function' and _G._mw_anti_map_wraps_v[_G._mw_record_anti_link] ~= CUR_VER then
    local prevRec = unwrapAntiMap(_G._mw_record_anti_link)
    local wRec = function(tag, fromUin, ...)
      local tg = tostring(tag or '')
      if tg:sub(1, 4) ~= 'map:' then
        local st = _G._mw_anti_map_stats
        if type(st) ~= 'table' then st = { total = 0, kicked = 0, by = {} }; _G._mw_anti_map_stats = st end
        st.by = st.by or {}
        st.total = (st.total or 0) + 1
        st.by[tg] = (st.by[tg] or 0) + 1
        local u = extractUinAny(fromUin)
        st.last = { tag = tg, uin = u, ts = os.time() }
      end
      return prevRec(tag, fromUin, ...)
    end
    markWrap(wRec)
    _G._mw_record_anti_link = wRec
    wrappedCnt = wrappedCnt + 1
  end
  _G._msr_taskblock = _G._msr_taskblock or {}
  local ptId = tonumber((SSTASKID and SSTASKID.PLAYER_TRANSMIT) or 10112) or 10112
  if antiMapEnabled() then
    _G._msr_taskblock[ptId] = true
    _G._msr_taskblock[10112] = true
  end
  _G._mw_anti_map_last_wraps = wrappedCnt
  return wrappedCnt
end
pcall(_G._mw_ai_ensure_hooks)
pcall(_G._mw_anti_chat_ghost_v2)
pcall(_G._mw_voice_shield_v2)
pcall(_G._mw_chatpush_rpc_fix_fn)
pcall(_G._mw_anti_map_v2_ensure)
_G._mw_ai_poll_tick_ver = 2
_G._mw_ai_poll_tick = function()
  if not _G._mw_ai_poller_v6 or type(_G._mw_ai_ensure_hooks) ~= 'function' or type(_G._mw_anti_chat_ghost_v2) ~= 'function' or type(_G._mw_voice_shield_v2) ~= 'function' or type(_G._mw_chatpush_rpc_fix_fn) ~= 'function' or type(_G._mw_anti_map_v2_ensure) ~= 'function' or _G._mw_anti_map_v2_ver ~= 7 then return 'NEED_INIT' end
  local clk = os.clock()
  if (clk - (_G._mw_ai_maint_clk or 0)) >= 0.5 then
    _G._mw_ai_maint_clk = clk
    pcall(_G._mw_ai_ensure_hooks)
    pcall(_G._mw_anti_chat_ghost_v2)
    pcall(_G._mw_voice_shield_v2)
    pcall(_G._mw_chatpush_rpc_fix_fn)
    pcall(function()
      local nowAM = os.time()
      local needAM = (nowAM - (_G._mw_anti_map_v2_ts or 0)) >= 3
      if not needAM and type(SandboxLuaMsg) == 'table' and type(SandboxLuaMsg.pool) == 'table' and SandboxLuaMsg.pool[7] and type(SandboxLuaMsg.pool[7].function_) == 'function' then
        if not (_G._mw_anti_map_wraps_v and _G._mw_anti_map_wraps_v[SandboxLuaMsg.pool[7].function_] == 7) then needAM = true end
      end
      if needAM then
        _G._mw_anti_map_v2_ts = nowAM
        _G._mw_anti_map_v2_ensure()
        if type(_G._mw_ensure_anti_link_hooks) == 'function' then pcall(_G._mw_ensure_anti_link_hooks) end
        if type(_G._mw_ensure_hooks) == 'function' then pcall(_G._mw_ensure_hooks) end
      end
    end)
    pcall(function()
      local nowT = os.time()
      _G._mw_voice_seen = _G._mw_voice_seen or {}
      local RID = RoomInteractiveData
      if RID and type(RID.voicingMap) == 'table' then
        for k, v in pairs(RID.voicingMap) do
          local u = tostring(k):match('^(%d+)')
          if u and tonumber(v) and tonumber(v) ~= 0 then _G._mw_voice_seen[u] = nowT end
        end
      end
      if RID and type(RID.otherVoiceSwitch) == 'table' then
        for k, v in pairs(RID.otherVoiceSwitch) do
          local u = tostring(k):match('^(%d+)')
          if u and (v == 'icon_voicing' or v == 'icon_voice_open' or v == 1 or v == true) then _G._mw_voice_seen[u] = nowT end
        end
      end
      if ClientCurGame and ClientCurGame.getNumPlayerBriefInfo then
        local pn = ClientCurGame:getNumPlayerBriefInfo() or 0
        for i = 0, pn - 1 do
          local b = ClientCurGame:getPlayerBriefInfo(i)
          if b and b.uin and (b.YMmicswitch == 1 or b.YMmicswitch == true) then
            _G._mw_voice_seen[tostring(b.uin)] = nowT
          end
        end
      end
      if (nowT - (_G._mw_voice_prune_ts or 0)) >= 60 then
        _G._mw_voice_prune_ts = nowT
        for u, ts in pairs(_G._mw_voice_seen) do
          if (nowT - (tonumber(ts) or 0)) > 120 then _G._mw_voice_seen[u] = nil end
        end
      end
    end)
  end
  if type(_G._mw_ai_in_queue) == 'table' and #_G._mw_ai_in_queue > 0 then
    _G._mw_ai_in_queue = {}
  end
  if type(_G._mw_ai_in_queue_v2) == 'table' and #_G._mw_ai_in_queue_v2 > 0 then
    local item = table.remove(_G._mw_ai_in_queue_v2, 1)
    return tostring(item.uin or 0) .. '\t' .. tostring(item.spk or '') .. '\t' .. tostring(item.q or '')
  end
  if not (RoomInteractiveData and type(RoomInteractiveData.chatMsg) == 'table') then return '' end
  local list = RoomInteractiveData.chatMsg
  local n = #list
  if n == 0 then _G._mw_ai_last_len = 0; return '' end
  if n < (_G._mw_ai_last_len or 0) then
    _G._mw_ai_seen_msg = {}
    _G._mw_ai_seen_cnt = 0
    _G._mw_ai_last_tail_sig = nil
  elseif (_G._mw_ai_seen_cnt or 0) > 500 then
    local fresh = {}
    local fcnt = 0
    for i = math.max(1, n - 100), n do
      local mm = list[i]
      if type(mm) == 'table' and type(mm.content) == 'string' then
        local mid = mm.id or mm.msgId or mm.time or ''
        local k = tostring(mid) .. '|' .. tostring(mm.uin or 0) .. '|' .. mm.content
        if not fresh[k] then fresh[k] = true; fcnt = fcnt + 1 end
      end
    end
    _G._mw_ai_seen_msg = fresh
    _G._mw_ai_seen_cnt = fcnt
  end
  -- O(1) fast-path: skip scanning when chat length and last 2 entries are unchanged (safe for 100-item ring buffer)
  local tailM = list[n]
  local prevM = (n > 1) and list[n - 1] or nil
  local tailSig = ((type(tailM) == 'table') and (tostring(tailM.id or tailM.msgId or tailM.time or '') .. '|' .. tostring(tailM.uin or 0) .. '|' .. tostring(tailM.content or '')) or '')
    .. '||' .. ((type(prevM) == 'table') and (tostring(prevM.id or prevM.msgId or prevM.time or '') .. '|' .. tostring(prevM.uin or 0) .. '|' .. tostring(prevM.content or '')) or '')
  if n == (_G._mw_ai_last_len or 0) and tailSig == _G._mw_ai_last_tail_sig and (_G._mw_ai_scan_dirty ~= true) then
    return ''
  end
  _G._mw_ai_last_len = n
  local parseFn = _G._mw_ai_parse_cmd
  local startIdx = math.max(1, n - 20)
  for i = startIdx, n do
    local m = list[i]
    if type(m) == 'table' and m.type ~= 'sys_msg' and type(m.content) == 'string' then
      local mid = m.id or m.msgId or m.time or ''
      local key = tostring(mid) .. '|' .. tostring(m.uin or 0) .. '|' .. m.content
      if not _G._mw_ai_seen_msg[key] then
        _G._mw_ai_seen_msg[key] = true
        _G._mw_ai_seen_cnt = (_G._mw_ai_seen_cnt or 0) + 1
        _G._mw_ai_scan_dirty = (i < n)
        local q = parseFn and parseFn(m.content) or nil
        if q and q ~= '' then
          if m.type == 'own_msg' and type(_G._mw_ai_pushed_q) == 'table' then
            local ts = _G._mw_ai_pushed_q[q:lower()]
            if ts and (os.time() - ts) < 30 then
              q = nil
            end
          end
          if q and q ~= '' then
            return tostring(m.uin or 0) .. '\t' .. tostring(m.speaker or '') .. '\t' .. q
          end
        elseif m.type == 'other_msg' and m.uin then
          local c = m.content:gsub('#c%x%x%x%x%x%x', ''):gsub('#[A-Za-z]%d*', ''):gsub('\226\129\160', ''):gsub('[\r\n\t]', ' ')
          return 'GUARD\t' .. tostring(m.uin) .. '\t' .. tostring(m.speaker or '') .. '\t' .. c
        elseif m.type == 'own_msg' and _G._mw_chat_bridge_on then
          local c = m.content:gsub('#c%x%x%x%x%x%x', ''):gsub('#[A-Za-z]%d*', ''):gsub('\226\129\160', ''):gsub('[\r\n\t]', ' ')
          local cTrim = c:match('^%s*(.-)%s*$') or ''
          local skipSelf = (cTrim == '')
          if not skipSelf then
            local cLow = cTrim:lower()
            if cLow:find('^%(phòng kia%)') or cLow:find('^%(phong kia%)') or cLow:find('^%(p%d+:') or cLow:find('^%(p%.') or cLow:find('^%[bên kia') or cLow:find('^%[ben kia') or cLow:find('^%[nối') or cTrim:find('^%[NỐI') or cLow:find('^%[noi ') or cLow:find('^%[chat ') or cLow:find('^%[mic ') or cLow:find('^%[loa ') or cLow:find('^%[vệ sĩ ai%]') or cLow:find('^%[chatma') or cLow:find('^%[ho so%]') or cLow:find('^%[soi ') or cTrim:find('^%[HƯỚNG DẪN') or cTrim:find('^%[LỆNH ') or cLow:find('^hai~') then
              skipSelf = true
            elseif type(_G._mw_ai_self_sent) == 'table' and _G._mw_ai_self_sent[cTrim] and (os.time() - _G._mw_ai_self_sent[cTrim]) < 20 then
              skipSelf = true
            end
          end
          if not skipSelf then
            local spk = tostring(m.speaker or '')
            if spk == '' and CurMainPlayer and CurMainPlayer.getNickName then
              pcall(function() spk = tostring(CurMainPlayer:getNickName() or '') end)
            end
            return 'OWNCHAT\t' .. tostring(m.uin or 0) .. '\t' .. spk .. '\t' .. cTrim
          end
        end
      end
    end
  end
  _G._mw_ai_last_tail_sig = tailSig
  _G._mw_ai_scan_dirty = false
  return ''
end
return 'POLL_V9_INIT:' .. tostring(_G._mw_ai_last_len)
'@

$PollChatLua = "return (_G._mw_ai_poll_tick_ver == 2 and type(_G._mw_ai_poll_tick) == 'function') and _G._mw_ai_poll_tick() or 'NEED_INIT'"

$GetVoiceLua = @'
local out, state, inRoom = {}, {}, {}
local nowT = os.time()
if ClientCurGame and ClientCurGame.getNumPlayerBriefInfo then
  local pn = ClientCurGame:getNumPlayerBriefInfo() or 0
  for i = 0, pn - 1 do
    local b = ClientCurGame:getPlayerBriefInfo(i)
    if b and b.uin then
      local u = tostring(b.uin)
      inRoom[u] = true
      if b.YMmicswitch == 1 or b.YMmicswitch == true then state[u] = 3 end
    end
  end
end
local RID = RoomInteractiveData
if RID and type(RID.voicingMap) == 'table' then
  for k, v in pairs(RID.voicingMap) do
    local u = tostring(k):match('^(%d+)')
    if u and (not next(inRoom) or inRoom[u]) then
      if tonumber(v) and tonumber(v) ~= 0 then state[u] = 3
      elseif not state[u] then state[u] = 1 end
    end
  end
end
if RID and type(RID.otherVoiceSwitch) == 'table' then
  for k, v in pairs(RID.otherVoiceSwitch) do
    local u = tostring(k):match('^(%d+)')
    if u and (not next(inRoom) or inRoom[u]) and (v == 'icon_voicing' or v == 'icon_voice_open' or v == 1 or v == true) then state[u] = 3 end
  end
end
if type(_G._mw_voice_seen) == 'table' then
  for u, ts in pairs(_G._mw_voice_seen) do
    local age = nowT - (tonumber(ts) or 0)
    if (not next(inRoom) or inRoom[u]) and age <= 45 then
      local lvl = (age <= 10) and 3 or 2
      state[u] = math.max(state[u] or 0, lvl)
    end
  end
end
if type(YouMeVoiceMgr) == 'table' then
  if type(YouMeVoiceMgr.roomPlayers) == 'table' then
    for k, v in pairs(YouMeVoiceMgr.roomPlayers) do
      local u = tostring(k):match('^(%d+)')
      if u and (not next(inRoom) or inRoom[u]) and not state[u] then state[u] = 1 end
    end
  end
  if type(YouMeVoiceMgr.muteList) == 'table' then
    for k, _ in pairs(YouMeVoiceMgr.muteList) do
      local u = tostring(k):match('^(%d+)')
      if u and (not next(inRoom) or inRoom[u]) and not state[u] then state[u] = 1 end
    end
  end
end
for u, st in pairs(state) do out[#out+1] = u .. '=' .. tostring(st) end
return table.concat(out, '|')
'@
$GetSnapshotLua = @'
local sep = string.char(30)
local roster, seen, inRoom = {}, {}, {}
local nowT = os.time()
pcall(function()
  local myUin = AccountManager and AccountManager.getUin and AccountManager:getUin() or 0
  local myNick = AccountManager and AccountManager.getNickName and AccountManager:getNickName() or ''
  if myUin and myUin > 0 then
    local un = tonumber(myUin)
    seen[un] = true
    inRoom[tostring(myUin)] = true
    roster[#roster+1] = tostring(myUin) .. '=' .. tostring(myNick ~= '' and myNick or myUin):gsub('[\r\n|\30]', ' ')
  end
  if ClientCurGame and ClientCurGame.getNumPlayerBriefInfo then
    local count = ClientCurGame:getNumPlayerBriefInfo() or 0
    for i = 0, count - 1 do
      local b = ClientCurGame:getPlayerBriefInfo(i)
      if b and b.uin then
        local u = tonumber(b.uin)
        if u and not seen[u] then
          seen[u] = true
          inRoom[tostring(u)] = true
          local nm = tostring(b.nickname or b.name or b.nickName or b.NickName or u)
          roster[#roster+1] = tostring(u) .. '=' .. nm:gsub('[\r\n|\30]', ' ')
        end
      end
    end
  end
end)
local chats = {}
pcall(function()
  local list = RoomInteractiveData and RoomInteractiveData.chatMsg or {}
  for i = math.max(1, #list - 13), #list do
    local m = list[i]
    if type(m) == 'table' and m.type ~= 'sys_msg' and type(m.content) == 'string' then
      local c = m.content:gsub('#c%x%x%x%x%x%x', ''):gsub('#[A-Za-z]%d*', ''):gsub('[\r\n\30]', ' ')
      chats[#chats+1] = '[CHAT ' .. tostring(m.uin or 0) .. '=' .. tostring(m.speaker or ''):gsub('[\r\n\30]', ' ') .. ']: ' .. c
    end
  end
end)
local voice = {}
pcall(function()
  local vs = {}
  if type(_G._mw_voice_seen) == 'table' then
    for u, ts in pairs(_G._mw_voice_seen) do
      local age = nowT - (tonumber(ts) or 0)
      if (not next(inRoom) or inRoom[u]) and age <= 45 then vs[u] = (age <= 10) and 3 or 2 end
    end
  end
  for u, st in pairs(vs) do voice[#voice+1] = u .. '=' .. tostring(st) end
end)
local muted = {}
pcall(function()
  if type(_G._mw_chatmute_orig) == 'table' then
    for u, nm in pairs(_G._mw_chatmute_orig) do
      muted[#muted+1] = tostring(u) .. '=' .. tostring(nm or ''):gsub('[\r\n|\30]', ' ')
    end
  end
end)
return table.concat(roster, '|') .. sep .. table.concat(chats, '\n') .. sep .. table.concat(voice, '|') .. sep .. table.concat(muted, '|')
'@
$GetRoomInfoLua = @'
local out = {}
local function t(name, fn)
  local ok, v = pcall(fn)
  if ok and v ~= nil and v ~= '' then out[#out+1] = name .. '=' .. tostring(v) end
end
t('cg_getOwnerUin', function() return ClientCurGame and ClientCurGame.getOwnerUin and ClientCurGame:getOwnerUin() end)
t('cg_getOwner',    function() return ClientCurGame and ClientCurGame.getOwner and ClientCurGame:getOwner() end)
t('cg_isHost',      function() return ClientCurGame and ClientCurGame.isHost and ClientCurGame:isHost() end)
t('ri_ownerUin',    function() return RoomInfoData and (RoomInfoData.ownerUin or RoomInfoData.owner or RoomInfoData.hostUin) end)
t('rd_ownerUin',    function() return RoomData and (RoomData.ownerUin or RoomData.owner or RoomData.hostUin) end)
t('gvs_owner',      function() return GameVmSeversList and GameVmSeversList.room and GameVmSeversList.room.getOwnerUin and GameVmSeversList.room:getOwnerUin() end)
t('my_uin',         function() return AccountManager and AccountManager.getUin and AccountManager:getUin() end)
t('my_nick',        function() return AccountManager and AccountManager.getNickName and AccountManager:getNickName() end)
t('room_id',        function() return RoomInfoData and RoomInfoData.roomId end)
t('room_name',      function() return RoomInfoData and (RoomInfoData.roomName or RoomInfoData.name) end)
return table.concat(out, '|')
'@
$GetRosterLua = @'
local out = {}
local seen = {}
pcall(function()
  local myUin = AccountManager and AccountManager.getUin and AccountManager:getUin() or 0
  local myNick = AccountManager and AccountManager.getNickName and AccountManager:getNickName() or ''
  if myUin and myUin > 0 then
    seen[tonumber(myUin)] = true
    out[#out+1] = tostring(myUin) .. '=' .. tostring(myNick ~= '' and myNick or myUin):gsub('[\r\n|]', ' ')
  end
  if ClientCurGame and ClientCurGame.getNumPlayerBriefInfo then
    local count = ClientCurGame:getNumPlayerBriefInfo() or 0
    for i = 1, count do
      local b = ClientCurGame:getPlayerBriefInfo(i - 1)
      if b and b.uin then
        local u = tonumber(b.uin)
        if u and not seen[u] then
          seen[u] = true
          local nm = tostring(b.nickname or b.name or b.nickName or b.NickName or u)
          out[#out+1] = tostring(u) .. '=' .. nm:gsub('[\r\n|]', ' ')
        end
      end
    end
  end
end)
return table.concat(out, '|')
'@

$script:LogUtf8Enc = New-Object System.Text.UTF8Encoding($false)
$script:LogWriteCount = 0
function Write-BridgeLog([string]$msg) {
    try {
        $script:LogWriteCount++
        if (($script:LogWriteCount % 120) -eq 1 -and (Test-Path $LogFile)) {
            $fi = New-Object System.IO.FileInfo($LogFile)
            if ($fi.Length -gt 2097152) {
                $prev = $LogFile -replace '\.log$', '.prev.log'
                try { [System.IO.File]::Copy($LogFile, $prev, $true); [System.IO.File]::WriteAllText($LogFile, "", $script:LogUtf8Enc) } catch {}
            }
        }
        $line = "[$([DateTime]::Now.ToString('HH:mm:ss'))] $msg`r`n"
        [System.IO.File]::AppendAllText($LogFile, $line, $script:LogUtf8Enc)
    } catch {}
}

# Persistent keep-alive TCP IPC connection to MiniGameApp.exe (127.0.0.1:19699) — <1ms roundtrip, zero socket churn.
$script:IpcTcp = $null
$script:IpcStream = $null
$script:IpcReader = $null
function Close-IpcSocket {
    try { if ($script:IpcReader) { $script:IpcReader.Dispose() } } catch {}
    try { if ($script:IpcTcp) { $script:IpcTcp.Close() } } catch {}
    $script:IpcReader = $null
    $script:IpcStream = $null
    $script:IpcTcp = $null
}
$script:HeadlessFollowEnabled = ((Get-CfgVar "MW_AI_HEADLESS_FOLLOW" "1") -ne "0")
if ((Get-CfgVar "MW_AI_HEADLESS_ONLY" "0") -eq "1") { $HeadlessOnly = $true }
$script:HeadlessFollowUid = if ($FollowUid -and $FollowUid -match '^\d{5,}$') { $FollowUid.Trim() } else { $OwnerUin }
$script:HeadlessAiActive = $false
$script:LastLocalIpcOkUtc = [DateTime]::MinValue
$script:LastLocalInRoomUtc = [DateTime]::MinValue
$script:LastLocalIpcProbeUtc = [DateTime]::MinValue
$script:LastHeadlessRetryUtc = [DateTime]::MinValue
$script:HeadlessRoomOwner = ""

function Connect-IpcSocket([int]$recvTimeoutMs = 4000) {
    if ($HeadlessOnly) { return $false }
    if ($script:IpcTcp -and $script:IpcTcp.Connected -and $script:IpcStream -and $script:IpcReader) {
        $script:IpcTcp.ReceiveTimeout = $recvTimeoutMs
        return $true
    }
    if ($script:HeadlessAiActive -and $script:LastLocalIpcProbeUtc -ne [DateTime]::MinValue -and (([DateTime]::UtcNow - $script:LastLocalIpcProbeUtc).TotalSeconds -lt 5.0)) {
        return $false
    }
    $script:LastLocalIpcProbeUtc = [DateTime]::UtcNow
    Close-IpcSocket
    try {
        $tcp = New-Object System.Net.Sockets.TcpClient
        $tcp.NoDelay = $true
        $ar = $tcp.BeginConnect($IpcHost, $IpcPort, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne(1200, $false)) { $tcp.Close(); return $false }
        $tcp.EndConnect($ar)
        $tcp.ReceiveTimeout = $recvTimeoutMs
        $tcp.SendTimeout = 4000
        $s = $tcp.GetStream()
        $sr = New-Object IO.StreamReader($s, [Text.Encoding]::UTF8, $false, 16384, $true)
        $script:IpcTcp = $tcp
        $script:IpcStream = $s
        $script:IpcReader = $sr
        return $true
    } catch {
        Close-IpcSocket
        return $false
    }
}
function Invoke-IpcJsonLine([string]$reqLine, [int]$recvTimeoutMs = 4000) {
    $b = [Text.Encoding]::UTF8.GetBytes($reqLine)
    for ($try = 0; $try -lt 2; $try++) {
        if (-not (Connect-IpcSocket $recvTimeoutMs)) { return $null }
        try {
            $script:IpcStream.Write($b, 0, $b.Length)
            $script:IpcStream.Flush()
            $raw = $script:IpcReader.ReadLine()
            if (-not $raw) {
                Close-IpcSocket
                continue
            }
            return ($raw.Trim() | ConvertFrom-Json)
        } catch {
            Close-IpcSocket
        }
    }
    return $null
}
function Invoke-IpcEval([string]$code) {
    $req = (@{ cmd = "lua_eval"; code = $code } | ConvertTo-Json -Compress) + "`n"
    return Invoke-IpcJsonLine $req 4000
}
$script:PollChatBytes = [Text.Encoding]::UTF8.GetBytes((@{ cmd = "lua_eval"; code = $PollChatLua } | ConvertTo-Json -Compress) + "`n")
function Invoke-IpcPollFast {
    $b = $script:PollChatBytes
    for ($try = 0; $try -lt 2; $try++) {
        if (-not (Connect-IpcSocket 2500)) { return $null }
        try {
            $script:IpcStream.Write($b, 0, $b.Length)
            $script:IpcStream.Flush()
            $raw = $script:IpcReader.ReadLine()
            if (-not $raw) {
                Close-IpcSocket
                continue
            }
            $t = $raw.Trim()
            $script:LastLocalIpcOkUtc = [DateTime]::UtcNow
            # Zero-JSON fast-path for 99.5% of idle ticks (handles both direct and _via_tcp wrapper)
            if ($t -eq '{"_via_tcp":true,"ok":true,"result":""}' -or $t -eq '{"ok":true,"result":""}' -or $t -eq '{"result":"","ok":true}') {
                return $null
            }
            $script:LastLocalInRoomUtc = [DateTime]::UtcNow
            return ($t | ConvertFrom-Json)
        } catch {
            Close-IpcSocket
        }
    }
    return $null
}

# === HEADLESS FOLLOW AI MODE (Phone / VPS / 24/7 via mw_chatwatch.exe RakNet, zero MiniGameApp.exe needed) ===
if (-not ('MwHeadlessAiFollower' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

public static class MwHeadlessAiFollower {
    private static readonly object Sync = new object();
    private static Process Proc;
    private static StreamWriter InWriter;
    private static ConcurrentQueue<string> ChatQ = new ConcurrentQueue<string>();
    private static ConcurrentQueue<string> StatusQ = new ConcurrentQueue<string>();
    private static ConcurrentDictionary<string, long> SelfEchoMs = new ConcurrentDictionary<string, long>();
    private static volatile bool ReadyFlag = false;
    private static long ReadyAtUtcMs = 0;
    private static string ReadyJson = "";
    private static string BotUin = "";
    private static string RoomOwner = "";
    private static string RoomRid = "";
    private static string FollowUid = "";
    private static string LastErr = "";
    private static int ReqSeq = 0;

    private static string StripTags(string s) {
        if (string.IsNullOrEmpty(s)) return "";
        string r = Regex.Replace(s, "#c[0-9a-fA-F]{6}|#[A-Za-z]\\d*", "");
        r = r.Replace("\u2060", "").Replace("\r", " ").Replace("\n", " ").Replace("\t", " ");
        return Regex.Replace(r, "\\s+", " ").Trim();
    }

    public static void RememberSelfSent(string text) {
        string k = StripTags(text);
        if (string.IsNullOrEmpty(k)) return;
        long now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        SelfEchoMs[k] = now;
        if (SelfEchoMs.Count > 64) {
            foreach (var kv in SelfEchoMs) {
                if ((now - kv.Value) > 12000) {
                    long dummy;
                    SelfEchoMs.TryRemove(kv.Key, out dummy);
                }
            }
        }
    }

    public static bool IsRecentSelfEcho(string text) {
        string k = StripTags(text);
        if (string.IsNullOrEmpty(k)) return false;
        long ts;
        if (SelfEchoMs.TryGetValue(k, out ts)) {
            long now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            if ((now - ts) <= 10000) return true;
            long dummy;
            SelfEchoMs.TryRemove(k, out dummy);
        }
        return false;
    }

    public static bool IsAlive() {
        lock (Sync) {
            try { return Proc != null && !Proc.HasExited && ReadyFlag; } catch { return false; }
        }
    }

    public static string GetBotUin() { lock (Sync) { return BotUin ?? ""; } }
    public static string GetOwner()  { lock (Sync) { return RoomOwner ?? ""; } }
    public static string GetRid()    { lock (Sync) { return RoomRid ?? ""; } }
    public static bool IsCloudRoom() { lock (Sync) { return ReadyFlag && !string.IsNullOrEmpty(RoomRid) && RoomRid.IndexOf('_') >= 0; } }
    public static string GetLastErr(){ lock (Sync) { return LastErr ?? ""; } }

    public static string GetYouMeChannel() {
        string own, rid;
        lock (Sync) {
            if (!ReadyFlag) return "";
            own = RoomOwner ?? "";
            rid = RoomRid ?? "";
        }
        const string suffix = "_229546948ed9bc3008943cfed67b91e7";
        if (!string.IsNullOrEmpty(rid) && rid.IndexOf('_') >= 0) {
            using (var md5 = MD5.Create()) {
                byte[] h = md5.ComputeHash(Encoding.UTF8.GetBytes(rid));
                var sb = new StringBuilder(32);
                for (int i = 0; i < h.Length; i++) sb.Append(h[i].ToString("x2"));
                return sb.ToString() + suffix;
            }
        }
        if (!string.IsNullOrEmpty(own) && own != "0") return own + suffix;
        return "";
    }

    public static void Stop() {
        Process p = null;
        StreamWriter w = null;
        lock (Sync) {
            p = Proc; Proc = null;
            w = InWriter; InWriter = null;
            ReadyFlag = false;
            ReadyJson = "";
            BotUin = "";
            RoomOwner = "";
            RoomRid = "";
        }
        try { if (w != null) { w.WriteLine("QUIT"); w.Flush(); w.Close(); } } catch {}
        try {
            if (p != null && !p.HasExited) {
                if (!p.WaitForExit(800)) p.Kill();
            }
            if (p != null) p.Dispose();
        } catch {}
        string dump;
        while (ChatQ.TryDequeue(out dump)) {}
        while (StatusQ.TryDequeue(out dump)) {}
    }

    public static bool Start(string exePath, string followUid, int timeoutMs) {
        Stop();
        if (string.IsNullOrEmpty(exePath) || !File.Exists(exePath) || string.IsNullOrEmpty(followUid)) {
            lock (Sync) { LastErr = "missing_exe_or_uid"; }
            return false;
        }
        var psi = new ProcessStartInfo {
            FileName = exePath,
            Arguments = "--follow " + followUid + " 0 0",
            WorkingDirectory = Path.GetDirectoryName(exePath),
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = false,
            StandardOutputEncoding = Encoding.UTF8
        };
        Process p = new Process { StartInfo = psi };
        if (!p.Start()) {
            lock (Sync) { LastErr = "spawn_failed"; }
            return false;
        }
        StreamWriter w = new StreamWriter(p.StandardInput.BaseStream, new UTF8Encoding(false)) { AutoFlush = true };
        lock (Sync) {
            Proc = p;
            InWriter = w;
            FollowUid = followUid;
            ReadyFlag = false;
            LastErr = "";
        }
        ManualResetEventSlim evDone = new ManualResetEventSlim(false);
        Thread t = new Thread(() => {
            try {
                string line;
                while ((line = p.StandardOutput.ReadLine()) != null) {
                    line = line.Trim();
                    if (line.Length == 0) continue;
                    if (line.StartsWith("READY ")) {
                        string j = line.Substring(6).Trim();
                        var mBot = Regex.Match(j, "\"bot_uin\"\\s*:\\s*\"?(\\d+)\"?");
                        var mOwn = Regex.Match(j, "\"owner\"\\s*:\\s*\"?(\\d+)\"?");
                        var mRid = Regex.Match(j, "\"rid\"\\s*:\\s*\"([^\"]*)\"");
                        lock (Sync) {
                            ReadyJson = j;
                            if (mBot.Success) BotUin = mBot.Groups[1].Value;
                            if (mOwn.Success) RoomOwner = mOwn.Groups[1].Value;
                            if (mRid.Success) RoomRid = mRid.Groups[1].Value;
                            ReadyAtUtcMs = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                            ReadyFlag = true;
                        }
                        evDone.Set();
                    } else if (line.StartsWith("ERR ")) {
                        lock (Sync) { LastErr = line.Substring(4).Trim(); ReadyFlag = false; }
                        evDone.Set();
                    } else if (line.StartsWith("CHAT ")) {
                        long nowMs = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                        if (ReadyFlag && (nowMs - ReadyAtUtcMs) >= 1000) {
                            ChatQ.Enqueue(line.Substring(5).Trim());
                        }
                    } else if (line.StartsWith("STATUS ")) {
                        string sj = line.Substring(7).Trim();
                        if (sj.IndexOf("\"reconnected\"", StringComparison.OrdinalIgnoreCase) >= 0) {
                            var mBotR = Regex.Match(sj, "\"bot_uin\"\\s*:\\s*\"?(\\d+)\"?");
                            var mOwnR = Regex.Match(sj, "\"owner\"\\s*:\\s*\"?(\\d+)\"?");
                            var mRidR = Regex.Match(sj, "\"rid\"\\s*:\\s*\"([^\"]*)\"");
                            lock (Sync) {
                                if (mBotR.Success) BotUin = mBotR.Groups[1].Value;
                                if (mOwnR.Success) RoomOwner = mOwnR.Groups[1].Value;
                                if (mRidR.Success) RoomRid = mRidR.Groups[1].Value;
                                ReadyAtUtcMs = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                            }
                        }
                        StatusQ.Enqueue(sj);
                    }
                }
            } catch {}
            lock (Sync) {
                if (Proc == p) ReadyFlag = false;
            }
            evDone.Set();
        }) { IsBackground = true };
        t.Start();

        evDone.Wait(timeoutMs > 0 ? timeoutMs : 12000);
        if (!IsAlive()) {
            Stop();
            return false;
        }
        return true;
    }

    public static bool SendChat(string text, bool asBroadcast, string srcUinOverride) {
        if (string.IsNullOrEmpty(text)) return false;
        string clean = text.Replace("\r", " ").Replace("\n", " ").Trim();
        if (clean.Length == 0) return false;
        StreamWriter w;
        string srcU;
        lock (Sync) {
            if (Proc == null || Proc.HasExited || !ReadyFlag || InWriter == null) return false;
            w = InWriter;
            long botNum = 0;
            bool botIsSynth = (!string.IsNullOrEmpty(BotUin) && long.TryParse(BotUin, out botNum) && botNum >= 900000000L && botNum < 1000000000L);
            srcU = !string.IsNullOrEmpty(srcUinOverride)
                ? srcUinOverride
                : ((!string.IsNullOrEmpty(BotUin) && !botIsSynth)
                    ? BotUin
                    : (!string.IsNullOrEmpty(RoomOwner) ? RoomOwner : FollowUid));
        }
        if (string.IsNullOrEmpty(srcU)) srcU = "0";
        RememberSelfSent(clean);
        int id = Interlocked.Increment(ref ReqSeq);
        // Spawned Cloud watchers (silent=false, pktTarget=666) and P2P watchers both broadcast
        // 6026 HOST_BordCast (BRIDGEBC -> chat.sendChat) to all players as PB_CHAT_HC (4011).
        string cmd = (asBroadcast ? "BRIDGEBC " : "BRIDGECHAT ") + "hl" + id + " " + srcU + " " + clean;
        try {
            lock (Sync) {
                if (InWriter != null) {
                    InWriter.WriteLine(cmd);
                    InWriter.Flush();
                    return true;
                }
            }
        } catch {}
        return false;
    }

    public static string DequeueChat() {
        string s;
        return ChatQ.TryDequeue(out s) ? s : null;
    }

    public static string DequeueStatus() {
        string s;
        return StatusQ.TryDequeue(out s) ? s : null;
    }
}
"@ -ErrorAction Stop
}

$script:HeadlessChatHistory = New-Object System.Collections.Generic.List[string]
$script:HeadlessChatCounts = @{}
$script:HeadlessRoomPlayers = @{}
$script:HeadlessUidInfoCache = @{}

function Clear-HeadlessRoomState {
    $script:HeadlessChatHistory.Clear()
    $script:HeadlessChatCounts.Clear()
    $script:HeadlessRoomPlayers.Clear()
    $script:MicLockAll = $false
    $script:MicTargets = @{}
    if ($script:HeadlessMicLockedUids) { $script:HeadlessMicLockedUids.Clear() }
    $script:HeadlessMicLockCh = ""
}

function Resolve-HeadlessUidInfo([string]$uid, [bool]$force = $false) {
    $u = Normalize-MwUid $uid
    if (-not $u -or $u -notmatch '^\d{5,12}$') { return $null }
    $nowC = [DateTime]::UtcNow
    if ((-not $force) -and $script:HeadlessUidInfoCache.ContainsKey($u) -and ($nowC - $script:HeadlessUidInfoCache[$u].ts).TotalSeconds -lt 15.0) {
        return $script:HeadlessUidInfoCache[$u].data
    }
    $profExe = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_profile.exe" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_profile.exe" }
    if (-not (Test-Path $profExe)) { return $null }
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $profExe
        $psi.Arguments = "$u --json"
        $psi.WorkingDirectory = (Split-Path -Parent $profExe)
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $false
        $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
        $pr = [System.Diagnostics.Process]::Start($psi)
        if (-not $pr) { return $null }
        $outTask = $pr.StandardOutput.ReadToEndAsync()
        $exitedOk = $pr.WaitForExit(4500)
        if (-not $exitedOk) {
            try { if (-not $pr.HasExited) { $pr.Kill() } } catch {}
            $pr.Dispose()
            return $null
        }
        $outTxt = ""
        try {
            if ($outTask.Wait(1000)) { $outTxt = $outTask.Result }
        } catch {}
        $pr.Dispose()
        if (-not $outTxt) { return $null }
        # Strip any diagnostic prefix lines (e.g. "[*] dung session cache...") before JSON array
        $jStart = -1
        $linesOut = $outTxt -split "`r?`n"
        for ($li = 0; $li -lt $linesOut.Count; $li++) {
            $lt = $linesOut[$li].Trim()
            if ($lt -eq "[" -or $lt.StartsWith("[{")) { $jStart = $li; break }
        }
        if ($jStart -lt 0) { return $null }
        $jsonClean = ($linesOut[$jStart..($linesOut.Count - 1)] -join "`n").Trim()
        $arr = $jsonClean | ConvertFrom-Json
        if (-not $arr -or $arr.Count -eq 0) { return $null }
        $rec = $arr[0]
        if ($rec.data) { $rec = $rec.data }
        $rid = ""
        $rState = ""
        $rOwner = $u
        if ($rec.room) {
            if ($rec.room.room_id) { $rid = [string]$rec.room.room_id }
            if ($rec.room.state) { $rState = [string]$rec.room.state }
            if ($rec.room.host_uin -and ([string]$rec.room.host_uin) -match '^\d{5,12}$') { $rOwner = Normalize-MwUid ([string]$rec.room.host_uin) }
        }
        if ((-not $rid) -and $rec.friend_info -and $rec.friend_info.roomstatus -and $rec.friend_info.roomstatus.roomid) {
            $rid = [string]$rec.friend_info.roomstatus.roomid
        }
        if ($rid -match '^(\d{5,12})_') { $rOwner = Normalize-MwUid $Matches[1] }
        elseif ($rid -match '^\d{5,12}$') { $rOwner = Normalize-MwUid $rid }
        $isOnl = $null
        if ($rec.friend_info -and $null -ne $rec.friend_info.online) { $isOnl = [bool]$rec.friend_info.online }
        elseif ($null -ne $rec.online) { $isOnl = [bool]$rec.online }
        $pList = New-Object System.Collections.Generic.List[hashtable]
        $seenP = New-Object System.Collections.Generic.HashSet[string]
        if ($rec.room_players) {
            foreach ($rp in @($rec.room_players)) {
                $ru = Normalize-MwUid ([string]$rp.uin)
                $rn = if ($rp.nick) { ([string]$rp.nick).Trim() } elseif ($rp.name) { ([string]$rp.name).Trim() } else { "" }
                if ($ru -and $ru.Length -ge 5 -and $seenP.Add($ru)) {
                    $pList.Add(@{ uin = $ru; name = $rn })
                }
            }
        }
        if ($rec.friend_info -and $rec.friend_info.roomstatus -and $rec.friend_info.roomstatus.uinlist) {
            foreach ($ruRaw in ([string]$rec.friend_info.roomstatus.uinlist -split ',')) {
                $ru = Normalize-MwUid $ruRaw.Trim()
                if ($ru -and $ru.Length -ge 5 -and $seenP.Add($ru)) {
                    $pList.Add(@{ uin = $ru; name = "" })
                }
            }
        }
        $ownNick = ""
        try {
            if ($rec.baseinfo -and $rec.baseinfo.RoleInfo -and $rec.baseinfo.RoleInfo.NickName) { $ownNick = ([string]$rec.baseinfo.RoleInfo.NickName).Trim() }
            elseif ($rec.profile -and $rec.profile.RoleInfo -and $rec.profile.RoleInfo.NickName) { $ownNick = ([string]$rec.profile.RoleInfo.NickName).Trim() }
            elseif ($rec.baseinfo -and $rec.baseinfo.profile -and $rec.baseinfo.profile.RoleInfo -and $rec.baseinfo.profile.RoleInfo.NickName) { $ownNick = ([string]$rec.baseinfo.profile.RoleInfo.NickName).Trim() }
        } catch {}
        $data = @{
            ok         = $true
            uin        = $u
            nick       = $ownNick
            room_id    = $rid
            room_owner = $rOwner
            room_state = $rState
            online     = $isOnl
            players    = $pList.ToArray()
        }
        if ($script:HeadlessUidInfoCache.Count -gt 80) { $script:HeadlessUidInfoCache.Clear() }
        $script:HeadlessUidInfoCache[$u] = @{ ts = $nowC; data = $data }
        return $data
    } catch { return $null }
}

function Hydrate-HeadlessRoomNicks([string[]]$uids) {
    $todo = New-Object System.Collections.Generic.List[string]
    $seenH = New-Object System.Collections.Generic.HashSet[string]
    foreach ($rawU in @($uids)) {
        $u = Normalize-MwUid ([string]$rawU)
        if (-not ($u -match '^\d{5,12}$') -or (-not $seenH.Add($u))) { continue }
        $curN = if ($script:HeadlessRoomPlayers.ContainsKey($u)) { [string]$script:HeadlessRoomPlayers[$u] } elseif ($RecentPlayers.ContainsKey($u)) { [string]$RecentPlayers[$u] } else { "" }
        if ($curN -and $curN -notmatch '^UID_\d+$') { continue }
        $dbNick = ""
        try {
            if ($AltsDbPath) { $dbNick = [MwAltsFastIndex]::GetNick($AltsDbPath, $u) }
        } catch {}
        if ($dbNick -and $dbNick -notmatch '^UID_\d+$') {
            $cleanN = ($dbNick -replace '[\|\r\n]', ' ').Trim()
            if ($cleanN) {
                $RecentPlayers[$u] = $cleanN
                if ($script:HeadlessRoomPlayers.ContainsKey($u)) { $script:HeadlessRoomPlayers[$u] = $cleanN }
                continue
            }
        }
        if ($todo.Count -lt 8) { $todo.Add($u) }
    }
    if ($todo.Count -eq 0) { return }
    $profExe = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_profile.exe" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_profile.exe" }
    if (-not (Test-Path $profExe)) { return }
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $profExe
        $psi.Arguments = (($todo.ToArray() -join ' ') + " --json")
        $psi.WorkingDirectory = (Split-Path -Parent $profExe)
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $false
        $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
        $pr = [System.Diagnostics.Process]::Start($psi)
        if (-not $pr) { return }
        $outTask = $pr.StandardOutput.ReadToEndAsync()
        $okExit = $pr.WaitForExit(9000)
        if (-not $okExit) {
            try { if (-not $pr.HasExited) { $pr.Kill() } } catch {}
            $pr.Dispose()
            return
        }
        $outTxt = ""
        try { if ($outTask.Wait(1500)) { $outTxt = $outTask.Result } } catch {}
        $pr.Dispose()
        if (-not $outTxt) { return }
        $linesOut = $outTxt -split "`r?`n"
        $jStart = -1
        for ($li = 0; $li -lt $linesOut.Count; $li++) {
            $lt = $linesOut[$li].Trim()
            if ($lt -eq "[" -or $lt.StartsWith("[{")) { $jStart = $li; break }
        }
        if ($jStart -lt 0) { return }
        $arr = (($linesOut[$jStart..($linesOut.Count - 1)] -join "`n").Trim()) | ConvertFrom-Json
        foreach ($item in @($arr)) {
            $rec = if ($item.data) { $item.data } else { $item }
            if (-not $rec) { continue }
            $ruRaw = if ($rec.uin) { [string]$rec.uin } else { [string]$item.uin }
            $ru = Normalize-MwUid $ruRaw
            if (-not ($ru -match '^\d{5,12}$')) { continue }
            $rn = ""
            if ($rec.baseinfo -and $rec.baseinfo.RoleInfo -and $rec.baseinfo.RoleInfo.NickName) { $rn = ([string]$rec.baseinfo.RoleInfo.NickName).Trim() }
            elseif ($rec.profile -and $rec.profile.RoleInfo -and $rec.profile.RoleInfo.NickName) { $rn = ([string]$rec.profile.RoleInfo.NickName).Trim() }
            elseif ($rec.baseinfo -and $rec.baseinfo.profile -and $rec.baseinfo.profile.RoleInfo -and $rec.baseinfo.profile.RoleInfo.NickName) { $rn = ([string]$rec.baseinfo.profile.RoleInfo.NickName).Trim() }
            $rn = ($rn -replace '[\|\r\n]', ' ').Trim()
            if ($rn) {
                $RecentPlayers[$ru] = $rn
                if ($script:HeadlessRoomPlayers.ContainsKey($ru)) { $script:HeadlessRoomPlayers[$ru] = $rn }
            }
        }
    } catch {}
}

$script:LastHeadlessRosterSyncUtc = [DateTime]::MinValue
$script:HeadlessAntiMicOn = $true
$script:HeadlessAntiMicSuspects = @{}
$script:HeadlessAntiMicAnnounced = @{}
$script:LastHeadlessAntiMicAllowUtc = [DateTime]::MinValue
$script:LastHeadlessAntiMicAllowCsv = ""

if (-not ('MwHeadlessAntiMicGuard' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Threading;

public static class MwHeadlessAntiMicGuard {
    private static readonly object Sync = new object();
    private static Process Proc;
    private static StreamWriter InWriter;
    private static string ActiveChannel = "";
    private static int ActivePid = 0;
    private static int KickTotal = 0;
    private static ConcurrentQueue<string> SuspectQ = new ConcurrentQueue<string>();
    private static ConcurrentQueue<string> KickedQ = new ConcurrentQueue<string>();
    private static ConcurrentQueue<string> EventQ = new ConcurrentQueue<string>();

    public static bool IsAlive() {
        lock (Sync) { return Proc != null && !Proc.HasExited; }
    }
    public static string GetChannel() {
        lock (Sync) { return ActiveChannel ?? ""; }
    }
    public static int GetPid() {
        lock (Sync) { return (Proc != null && !Proc.HasExited) ? ActivePid : 0; }
    }
    public static int GetKickTotal() {
        return Volatile.Read(ref KickTotal);
    }
    public static void Stop() {
        Process p = null; StreamWriter w = null;
        lock (Sync) {
            p = Proc; w = InWriter;
            Proc = null; InWriter = null;
            ActiveChannel = ""; ActivePid = 0;
        }
        try { if (w != null) { w.WriteLine("QUIT"); w.Flush(); w.Close(); } } catch {}
        try {
            if (p != null && !p.HasExited) {
                if (!p.WaitForExit(600)) p.Kill();
            }
            if (p != null) p.Dispose();
        } catch {}
        string dump;
        while (SuspectQ.TryDequeue(out dump)) {}
        while (KickedQ.TryDequeue(out dump)) {}
        while (EventQ.TryDequeue(out dump)) {}
    }
    public static bool Start(string exePath, string channelId, string ctrlUin, string allowCsv) {
        Stop();
        if (string.IsNullOrEmpty(exePath) || !File.Exists(exePath) || string.IsNullOrEmpty(channelId)) return false;
        var psi = new ProcessStartInfo {
            FileName = exePath,
            Arguments = "--guard \"" + channelId + "\" " + ctrlUin + " \"" + (allowCsv ?? "") + "\"",
            WorkingDirectory = Path.GetDirectoryName(exePath),
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = false,
            StandardOutputEncoding = Encoding.UTF8
        };
        Process p = new Process { StartInfo = psi };
        if (!p.Start()) return false;
        StreamWriter w = new StreamWriter(p.StandardInput.BaseStream, new UTF8Encoding(false)) { AutoFlush = true };
        lock (Sync) {
            Proc = p;
            InWriter = w;
            ActiveChannel = channelId;
            ActivePid = p.Id;
        }
        Thread t = new Thread(() => {
            try {
                string line;
                while ((line = p.StandardOutput.ReadLine()) != null) {
                    line = line.Trim();
                    if (line.StartsWith("SUSPECT ")) {
                        string u = line.Substring(8).Trim();
                        if (u.Length >= 4) SuspectQ.Enqueue(u);
                    } else if (line.StartsWith("KICKED ")) {
                        string[] parts = line.Split(new[] {' '}, StringSplitOptions.RemoveEmptyEntries);
                        if (parts.Length >= 2) {
                            string kErr = parts.Length >= 3 ? parts[2].Trim() : "0";
                            if (kErr == "0") {
                                Interlocked.Increment(ref KickTotal);
                                KickedQ.Enqueue(parts[1].Trim());
                            } else {
                                EventQ.Enqueue("KICKED_ERR " + parts[1].Trim() + " " + kErr);
                            }
                        }
                    } else if (line.StartsWith("KICK_FAIL ") || line.StartsWith("KICK_GONE ")) {
                        EventQ.Enqueue(line);
                    }
                }
            } catch {}
            lock (Sync) {
                if (Proc == p) { Proc = null; InWriter = null; ActiveChannel = ""; ActivePid = 0; }
            }
        }) { IsBackground = true };
        t.Start();
        return true;
    }
    public static void SendCmd(string cmdLine) {
        if (string.IsNullOrEmpty(cmdLine)) return;
        lock (Sync) {
            if (Proc == null || Proc.HasExited || InWriter == null) return;
            try { InWriter.WriteLine(cmdLine); InWriter.Flush(); } catch {}
        }
    }
    public static string DequeueSuspect() { string s; return SuspectQ.TryDequeue(out s) ? s : null; }
    public static string DequeueKicked()  { string s; return KickedQ.TryDequeue(out s) ? s : null; }
    public static string DequeueEvent()   { string s; return EventQ.TryDequeue(out s) ? s : null; }
}
"@ -ErrorAction SilentlyContinue
}

function Test-IsFakeYouMeBotUid([string]$rawUid) {
    $u = ([string]$rawUid).Trim()
    if (-not $u) { return $false }
    if ($u -notmatch '^\d+$') { return $true }
    if ($u.Length -lt 9 -or $u.Length -gt 10) { return $true }
    # Known fake/eavesdropper YouMe UID ranges: 999xxxxxx, 988xxxxxx, 98xxxxxxx, 99xxxxxxx, >= 1900000000
    if ($u -match '^(?:98\d{7}|99\d{7}|19[89]\d{7})$') { return $true }
    $v = [int64]$u
    if ($v -lt 1000000000L -or $v -ge 1900000000L) { return $true }
    return $false
}

$script:OwnSignedGuardCacheKey = ""
$script:OwnSignedGuardCacheUins = @()

function Get-OwnSignedGuardUins([string]$ymCh) {
    if (-not $ymCh) { return @() }
    $tok = Get-DiscordBotToken
    if (-not $tok) { return @() }
    $ck = "$tok|$ymCh"
    if ($script:OwnSignedGuardCacheKey -eq $ck -and $script:OwnSignedGuardCacheUins.Count -gt 0) {
        return $script:OwnSignedGuardCacheUins
    }
    $list = New-Object System.Collections.Generic.List[string]
    $tags = @("pc", "pc_map", "gh_single", "gh_map", "ai_relay", "ai_listen", "ai_music", "ai_scan")
    $md5 = [System.Security.Cryptography.MD5]::Create()
    try {
        foreach ($tg in $tags) {
            for ($s = 0; $s -lt 8; $s++) {
                $bytes = [Text.Encoding]::UTF8.GetBytes("mw_guard_v1|$tok|$ymCh|$tg|$s")
                $hex = ([BitConverter]::ToString($md5.ComputeHash($bytes))).Replace("-", "").ToLowerInvariant()
                $val = [Convert]::ToUInt64($hex.Substring(0, 12), 16)
                $list.Add([string](1338100000L + [int64]($val % [uint64]900000)))
            }
        }
    } finally { $md5.Dispose() }
    $script:OwnSignedGuardCacheKey = $ck
    $script:OwnSignedGuardCacheUins = $list.ToArray()
    return $script:OwnSignedGuardCacheUins
}

function Register-LocalGuardUidFile([string]$uid, [int]$procId) {
    if (-not ($uid -match '^\d{5,12}$') -or $procId -le 0) { return }
    try {
        $baseDirA = if ($script:BridgeDir) { $script:BridgeDir } else { "C:\Users\PC\Desktop\mw_bot_cpp" }
        [MwAiVoiceRunner]::RegisterLocalGuardUid($baseDirA, $uid, $procId)
    } catch {}
}

function Get-HeadlessAntiMicAllowSet([string]$ymCh = "") {
    if (-not $ymCh) { $ymCh = [MwHeadlessAiFollower]::GetYouMeChannel() }
    $allow = New-Object System.Collections.Generic.HashSet[string]
    $addBoth = {
        param([string]$raw)
        $r = ([string]$raw).Trim()
        if ($r -and $r.Length -ge 4) {
            $null = $allow.Add($r)
            if ($r -match '^\d{10}$') { $null = $allow.Add($r) }
            elseif ($r -match '^\d{9}$') {
                $nu = Normalize-MwUid $r
                if ($nu) { $null = $allow.Add($nu) }
            }
        }
    }
    foreach ($u0 in @($OwnerUin, $script:LocalClientUin, $script:HeadlessRoomOwner, [MwHeadlessAiFollower]::GetBotUin())) {
        & $addBoth ([string]$u0)
    }
    # Trust all shared-secret signed PC/GitHub/AI guard & voice UIDs on this channel (zero mutual-kick with mw_bot.exe)
    if ($ymCh) {
        foreach ($su in @(Get-OwnSignedGuardUins $ymCh)) {
            $null = $allow.Add($su)
        }
    }
    try {
        $baseDirA = if ($script:BridgeDir) { $script:BridgeDir } else { "C:\Users\PC\Desktop\mw_bot_cpp" }
        foreach ($uidFileName in @("mw_local_music_uid.txt", "mw_local_voice_uid.txt")) {
            $ufPath = Join-Path $baseDirA $uidFileName
            if (Test-Path $ufPath) {
                foreach ($ln in @(Get-Content $ufPath -ErrorAction SilentlyContinue)) {
                    $t = ([string]$ln).Trim()
                    if (-not $t) { continue }
                    $parts = $t -split '\|'
                    $lp = $parts[0].Trim()
                    if (-not ($lp -match '^\d{5,12}$')) { continue }
                    if ($parts.Count -ge 2) {
                        $uPid = 0
                        if ([int]::TryParse($parts[1].Trim(), [ref]$uPid) -and $uPid -gt 0) {
                            $isAlivePid = $false
                            try {
                                $pr = [System.Diagnostics.Process]::GetProcessById($uPid)
                                if ($pr -and (-not $pr.HasExited)) { $isAlivePid = $true }
                                if ($pr) { $pr.Dispose() }
                            } catch {}
                            if (-not $isAlivePid) { continue }
                        }
                    }
                    & $addBoth $lp
                }
            }
        }
    } catch {}
    if ($script:HeadlessRoomPlayers) {
        foreach ($k in @($script:HeadlessRoomPlayers.Keys)) {
            & $addBoth ([string]$k)
        }
    }
    try {
        $wlPath = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_antibotmic_whitelist.txt" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_antibotmic_whitelist.txt" }
        if (Test-Path $wlPath) {
            foreach ($ln in @(Get-Content $wlPath -ErrorAction SilentlyContinue)) {
                if ($ln -match '(\d{5,12})') {
                    & $addBoth $Matches[1]
                }
            }
        }
    } catch {}
    return $allow
}

$script:HeadlessAntiMicKickDedup = @{}

function Sync-HeadlessAntiMicGuard {
    if (-not $script:HeadlessAntiMicOn -or (-not $script:HeadlessAiActive) -or (-not [MwHeadlessAiFollower]::IsAlive())) {
        if ([MwHeadlessAntiMicGuard]::IsAlive()) {
            [MwHeadlessAntiMicGuard]::Stop()
            $script:HeadlessAntiMicSuspects.Clear()
            $script:HeadlessAntiMicKickDedup.Clear()
            $script:LastHeadlessAntiMicAllowCsv = ""
        }
        return
    }
    $ymCh = [MwHeadlessAiFollower]::GetYouMeChannel()
    if (-not $ymCh -or $ymCh.IndexOf("_229546948ed9bc3008943cfed67b91e7") -lt 0) { return }

    $allowSet = Get-HeadlessAntiMicAllowSet $ymCh
    $allowCsv = (@($allowSet) | Sort-Object) -join ","
    $nowU = [DateTime]::UtcNow

    if ((-not [MwHeadlessAntiMicGuard]::IsAlive()) -or ([MwHeadlessAntiMicGuard]::GetChannel() -ne $ymCh)) {
        $vExe = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_voice.exe" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_voice.exe" }
        if (-not (Test-Path $vExe)) { return }
        $ctrlUin = Get-MwSignedVoiceUin $ymCh "ai_scan" 7
        if (-not ($ctrlUin -match '^\d{9,10}$')) {
            $hashVal = [Math]::Abs($ymCh.GetHashCode()) % 9000000
            $ctrlUin = [string](1990000000 + $hashVal)
        }
        $script:HeadlessAntiMicSuspects.Clear()
        $script:HeadlessAntiMicKickDedup.Clear()
        $script:LastHeadlessAntiMicAllowCsv = $allowCsv
        $script:LastHeadlessAntiMicAllowUtc = $nowU
        if ([MwHeadlessAntiMicGuard]::Start($vExe, $ymCh, $ctrlUin, $allowCsv)) {
            $gPid = [MwHeadlessAntiMicGuard]::GetPid()
            if ($gPid -gt 0) { Register-LocalGuardUidFile $ctrlUin $gPid }
            Write-BridgeLog "[HEADLESS-ANTIMIC] Started --guard on ch=$ymCh ctrl=$ctrlUin pid=$gPid allow=$($allowSet.Count)"
        }
        return
    }

    if ($allowCsv -ne $script:LastHeadlessAntiMicAllowCsv -or (($nowU - $script:LastHeadlessAntiMicAllowUtc).TotalSeconds -ge 12.0)) {
        [MwHeadlessAntiMicGuard]::SendCmd("ALLOW $allowCsv")
        $script:LastHeadlessAntiMicAllowCsv = $allowCsv
        $script:LastHeadlessAntiMicAllowUtc = $nowU
    }

    # Log KICK_FAIL / KICK_GONE / KICKED_ERR diagnostics from mw_voice.exe --guard
    while ($true) {
        $evLine = [MwHeadlessAntiMicGuard]::DequeueEvent()
        if (-not $evLine) { break }
        Write-BridgeLog "[HEADLESS-ANTIMIC] $evLine on ch=$ymCh"
        if ($evLine -match '^(?:KICK_GONE|KICK_FAIL)\s+(\S+)') {
            $script:HeadlessAntiMicSuspects.Remove($Matches[1])
        }
    }

    # Collect new SUSPECT events (KEEP EXACT RAW YouMe UID — NEVER run Normalize-MwUid on 9-digit fake bots!)
    while ($true) {
        $rawSu = [MwHeadlessAntiMicGuard]::DequeueSuspect()
        if (-not $rawSu) { break }
        $rawSu = $rawSu.Trim()
        if (-not $rawSu) { continue }
        if ($allowSet.Contains($rawSu)) {
            [MwHeadlessAntiMicGuard]::SendCmd("ADD_ALLOW $rawSu")
            continue
        }
        # Fake/eavesdropper bot UIDs (999xxxxxx, 988xxxxxx, 199xxxxxxx, 198xxxxxxx, non-10-digit) -> INSTANT 0ms CONFIRM_KICK 3600s!
        if (Test-IsFakeYouMeBotUid $rawSu) {
            $canKickNow = (-not $script:HeadlessAntiMicKickDedup.ContainsKey($rawSu)) -or ((($nowU - $script:HeadlessAntiMicKickDedup[$rawSu]).TotalSeconds) -ge 3.5)
            if ($canKickNow) {
                $script:HeadlessAntiMicKickDedup[$rawSu] = $nowU
                $script:HeadlessAntiMicSuspects.Remove($rawSu)
                [MwHeadlessAntiMicGuard]::SendCmd("CONFIRM_KICK $rawSu 3600")
                Write-BridgeLog "[HEADLESS-ANTIMIC] INSTANT CONFIRM_KICK fake-bot UID=$rawSu (3600s) on ch=$ymCh"
            }
            continue
        }
        if (-not $script:HeadlessAntiMicSuspects.ContainsKey($rawSu)) {
            $script:HeadlessAntiMicSuspects[$rawSu] = $nowU
            Write-BridgeLog "[HEADLESS-ANTIMIC] Observing suspect UID=$rawSu on ch=$ymCh"
        }
    }

    # Verify real-looking 10-digit suspects after observation window (5s P2P / 10s Cloud) against fresh live roster & CP room_owner
    $obsSec = if ([MwHeadlessAiFollower]::IsCloudRoom()) { 10.0 } else { 5.0 }
    $readySuspects = @()
    foreach ($k in @($script:HeadlessAntiMicSuspects.Keys)) {
        if ($allowSet.Contains($k)) {
            $script:HeadlessAntiMicSuspects.Remove($k)
            continue
        }
        if ((($nowU - $script:HeadlessAntiMicSuspects[$k]).TotalSeconds) -ge $obsSec) {
            $readySuspects += $k
        }
    }
    if ($readySuspects.Count -gt 0) {
        Sync-HeadlessRoomRoster $true
        $freshAllow = Get-HeadlessAntiMicAllowSet
        $freshCsv = (@($freshAllow) | Sort-Object) -join ","
        if ($freshCsv -ne $script:LastHeadlessAntiMicAllowCsv) {
            [MwHeadlessAntiMicGuard]::SendCmd("ALLOW $freshCsv")
            $script:LastHeadlessAntiMicAllowCsv = $freshCsv
        }
        $curOwner = Normalize-MwUid ([string]$script:HeadlessRoomOwner)
        foreach ($su in $readySuspects) {
            $script:HeadlessAntiMicSuspects.Remove($su)
            if ($freshAllow.Contains($su)) {
                [MwHeadlessAntiMicGuard]::SendCmd("ADD_ALLOW $su")
                continue
            }
            # Double-check suspect's live room_owner via mw_profile so a real room player whose roster lagged is NEVER falsely kicked
            $isRealMember = $false
            $verifiedNick = ""
            if ($su -match '^1\d{9}$' -and $curOwner) {
                try {
                    $sInfo = Resolve-HeadlessUidInfo $su $true
                    if ($sInfo -and $sInfo.ok -and $sInfo.room_owner -and (Normalize-MwUid ([string]$sInfo.room_owner)) -eq $curOwner) {
                        $isRealMember = $true
                        if ($sInfo.nick) { $verifiedNick = ([string]$sInfo.nick -replace '[\|\r\n]', ' ').Trim() }
                    }
                } catch {}
            }
            if ($isRealMember) {
                if (-not $verifiedNick) {
                    try { if ($AltsDbPath) { $verifiedNick = ([MwAltsFastIndex]::GetNick($AltsDbPath, $su) -replace '[\|\r\n]', ' ').Trim() } } catch {}
                }
                if ($verifiedNick) {
                    $script:HeadlessRoomPlayers[$su] = $verifiedNick
                    $RecentPlayers[$su] = $verifiedNick
                } elseif (-not $script:HeadlessRoomPlayers.ContainsKey($su)) {
                    $script:HeadlessRoomPlayers[$su] = "UID_$su"
                }
                [MwHeadlessAntiMicGuard]::SendCmd("ADD_ALLOW $su")
                Write-BridgeLog "[HEADLESS-ANTIMIC] Verified real room member UID=$su nick='$verifiedNick' (in room $curOwner) -> ADD_ALLOW"
                continue
            }
            $canKick = (-not $script:HeadlessAntiMicKickDedup.ContainsKey($su)) -or ((($nowU - $script:HeadlessAntiMicKickDedup[$su]).TotalSeconds) -ge 3.5)
            if ($canKick) {
                $script:HeadlessAntiMicKickDedup[$su] = $nowU
                [MwHeadlessAntiMicGuard]::SendCmd("CONFIRM_KICK $su 600")
                Write-BridgeLog "[HEADLESS-ANTIMIC] CONFIRM_KICK intruder UID=$su (600s) on ch=$ymCh"
            }
        }
    }

    # Announce confirmed kicks (err=0 only) in room chat (dedup 20s per UID)
    while ($true) {
        $ku = [MwHeadlessAntiMicGuard]::DequeueKicked()
        if (-not $ku) { break }
        $script:HeadlessAntiMicSuspects.Remove($ku)
        Write-BridgeLog "[HEADLESS-ANTIMIC] KICKED intruder UID=$ku from ch=$ymCh"
        $canAnn = (-not $script:HeadlessAntiMicAnnounced.ContainsKey($ku)) -or ((($nowU - $script:HeadlessAntiMicAnnounced[$ku]).TotalSeconds) -ge 20.0)
        if ($canAnn) {
            $script:HeadlessAntiMicAnnounced[$ku] = $nowU
            $null = Send-YellowRoomChat "[Anti-Mic] Phát hiện nghe lén (UID $ku) -> đã đá khỏi kênh mic!"
        }
    }
}

function Sync-HeadlessRoomRoster([bool]$force = $false) {
    if (-not $script:HeadlessAiActive -or (-not [MwHeadlessAiFollower]::IsAlive())) { return }
    $nowR = [DateTime]::UtcNow
    $syncMinSec = if ($AutoKickSet -and $AutoKickSet.Count -gt 0) { 8.0 } else { 25.0 }
    if ((-not $force) -and $script:LastHeadlessRosterSyncUtc -ne [DateTime]::MinValue -and (($nowR - $script:LastHeadlessRosterSyncUtc).TotalSeconds -lt $syncMinSec)) { return }
    $script:LastHeadlessRosterSyncUtc = $nowR
    $ownUid = [MwHeadlessAiFollower]::GetOwner()
    if (-not $ownUid -or $ownUid -notmatch '^\d{5,}$') { return }
    $info = Resolve-HeadlessUidInfo $ownUid $force
    if ($info -and $info.players -and $info.players.Count -gt 0) {
        $freshRoom = @{}
        $needNick = New-Object System.Collections.Generic.List[string]
        foreach ($rp in @($info.players)) {
            $ru = [string]$rp.uin
            $rn = ([string]$rp.name -replace '[\|\r\n]', ' ').Trim()
            if ($ru -and $ru.Length -ge 5) {
                if ($rn -and $rn -notmatch '^UID_\d+$') {
                    $RecentPlayers[$ru] = $rn
                    $freshRoom[$ru] = $rn
                } else {
                    if (-not $RecentPlayers.ContainsKey($ru)) { $RecentPlayers[$ru] = "UID_$ru" }
                    $freshRoom[$ru] = [string]$RecentPlayers[$ru]
                    if ([string]$freshRoom[$ru] -match '^UID_\d+$') { $needNick.Add($ru) }
                }
            }
        }
        if ($freshRoom.Count -gt 0) {
            foreach ($fk in @($freshRoom.Keys)) { $script:HeadlessRoomPlayers[$fk] = $freshRoom[$fk] }
        }
        if ($needNick.Count -gt 0) {
            Hydrate-HeadlessRoomNicks ($needNick.ToArray())
        }
    } elseif ($info -and $info.nick -and $ownUid) {
        $RecentPlayers[$ownUid] = ([string]$info.nick -replace '[\|\r\n]', ' ').Trim()
        $script:HeadlessRoomPlayers[$ownUid] = $RecentPlayers[$ownUid]
    }
}

$script:IsGithubRunner = ($env:GITHUB_ACTIONS -eq "true" -or $env:GITHUB_ACTIONS -eq "1")
$script:AiLeaseChId = ""
$script:AiLeaseMsgId = ""
$script:AiLeaseConfigMtime = [DateTime]::MinValue
$script:LastAiLeaseSyncUtc = [DateTime]::MinValue
$script:LastAiLeaseCheckUtc = [DateTime]::MinValue
$script:PcLeaseLastSuccessUtc = [DateTime]::MinValue
$script:PcLeaseActiveCached = $false
$script:GhStandbyLogged = $false

function Load-AiLeaseConfig([bool]$force = $false) {
    try {
        $chPath = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_channels.json" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_channels.json" }
        if (Test-Path $chPath) {
            $mt = (Get-Item -LiteralPath $chPath -ErrorAction SilentlyContinue).LastWriteTimeUtc
            if (-not $force -and $script:AiLeaseConfigMtime -eq $mt) { return }
            $script:AiLeaseConfigMtime = $mt
            $cj = Get-Content $chPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($cj.ai_lease_channel_id -and ([string]$cj.ai_lease_channel_id) -match '^\d{15,22}$') { $script:AiLeaseChId = [string]$cj.ai_lease_channel_id }
            if ($cj.ai_lease_message_id -and ([string]$cj.ai_lease_message_id) -match '^\d{15,22}$') { $script:AiLeaseMsgId = [string]$cj.ai_lease_message_id }
        }
    } catch {}
}

function Send-AiLeasePatch([string]$nodeTag, [int64]$tsEp, [string]$modeTag) {
    Load-AiLeaseConfig
    if (-not $script:AiLeaseChId -or -not $script:AiLeaseMsgId) { return }
    $tok = Get-DiscordBotToken
    if (-not $tok) { return }
    try {
        $url = "https://discord.com/api/v10/channels/$($script:AiLeaseChId)/messages/$($script:AiLeaseMsgId)"
        $req = [System.Net.HttpWebRequest]::Create($url)
        $req.Method = "PATCH"
        $req.Timeout = 2500
        $req.ReadWriteTimeout = 2500
        $req.UserAgent = "DiscordBot (mw_ai_bridge, 2.0)"
        $req.ContentType = "application/json; charset=utf-8"
        $req.Headers.Add("Authorization", "Bot $tok")
        $payload = (@{ content = "[AI-LEASE] node=$nodeTag ts=$tsEp mode=$modeTag" } | ConvertTo-Json -Compress)
        $bytes = [Text.Encoding]::UTF8.GetBytes($payload)
        $req.ContentLength = $bytes.Length
        $rs = $req.GetRequestStream()
        $rs.Write($bytes, 0, $bytes.Length)
        $rs.Close()
        $resp = $req.GetResponse()
        $resp.Close()
    } catch {
        $sc = Get-HttpStatus $_.Exception
        if ($sc -eq 404) {
            $script:AiLeaseConfigMtime = [DateTime]::MinValue
            Load-AiLeaseConfig $true
        }
    }
}

function Sync-PcAiLease([bool]$localGameActive) {
    if ($script:IsGithubRunner) { return }
    $nowU = [DateTime]::UtcNow
    if ($script:LastAiLeaseSyncUtc -ne [DateTime]::MinValue -and (($nowU - $script:LastAiLeaseSyncUtc).TotalSeconds -lt 15.0)) { return }
    $script:LastAiLeaseSyncUtc = $nowU
    $ep = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $mTag = if ($localGameActive) { "ipc" } elseif ($script:HeadlessAiActive) { "headless" } else { "idle" }
    Send-AiLeasePatch "PC" $ep $mTag
}

function Release-PcAiLease {
    if ($script:IsGithubRunner) { return }
    Send-AiLeasePatch "NONE" 0 "off"
}

function Test-PcAiLeaseActive {
    if (-not $script:IsGithubRunner) { return $false }
    $nowU = [DateTime]::UtcNow
    if ($script:LastAiLeaseCheckUtc -ne [DateTime]::MinValue -and (($nowU - $script:LastAiLeaseCheckUtc).TotalSeconds -lt 10.0)) {
        return $script:PcLeaseActiveCached
    }
    $script:LastAiLeaseCheckUtc = $nowU
    Load-AiLeaseConfig
    if (-not $script:AiLeaseChId -or -not $script:AiLeaseMsgId) {
        $script:PcLeaseActiveCached = $false
        return $false
    }
    $tok = Get-DiscordBotToken
    if (-not $tok) { return $false }
    try {
        $url = "https://discord.com/api/v10/channels/$($script:AiLeaseChId)/messages/$($script:AiLeaseMsgId)"
        $req = [System.Net.HttpWebRequest]::Create($url)
        $req.Method = "GET"
        $req.Timeout = 2500
        $req.ReadWriteTimeout = 2500
        $req.UserAgent = "DiscordBot (mw_ai_bridge, 2.0)"
        $req.Headers.Add("Authorization", "Bot $tok")
        $resp = $req.GetResponse()
        $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
        $raw = $sr.ReadToEnd()
        $sr.Close()
        $resp.Close()
        $script:PcLeaseLastSuccessUtc = $nowU
        $obj = $raw | ConvertFrom-Json
        $txt = if ($obj -and $obj.content) { [string]$obj.content } else { "" }
        if ($txt -match 'node=PC\s+ts=(\d+)') {
            $pcTs = [int64]$Matches[1]
            $age = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $pcTs
            $script:PcLeaseActiveCached = ($age -ge -30 -and $age -lt 40)
            return $script:PcLeaseActiveCached
        }
        $script:PcLeaseActiveCached = $false
    } catch {
        $sc = Get-HttpStatus $_.Exception
        if ($sc -eq 404) {
            $script:AiLeaseConfigMtime = [DateTime]::MinValue
            Load-AiLeaseConfig $true
            $script:PcLeaseActiveCached = $false
        } elseif ($script:PcLeaseActiveCached -and ($script:PcLeaseLastSuccessUtc -eq [DateTime]::MinValue -or ($nowU - $script:PcLeaseLastSuccessUtc).TotalSeconds -ge 45.0)) {
            $script:PcLeaseActiveCached = $false
        }
    }
    return $script:PcLeaseActiveCached
}

function Ensure-HeadlessAiFollower {
    if (-not $script:HeadlessFollowEnabled -and (-not $HeadlessOnly)) { return }
    $nowU = [DateTime]::UtcNow
    $localGameActive = (-not $HeadlessOnly) -and ($script:LastLocalIpcOkUtc -ne [DateTime]::MinValue) -and (($nowU - $script:LastLocalIpcOkUtc).TotalSeconds -lt 8.0) -and ($script:LastLocalInRoomUtc -ne [DateTime]::MinValue) -and (($nowU - $script:LastLocalInRoomUtc).TotalSeconds -lt 45.0)
    if ($script:IsGithubRunner) {
        if (Test-PcAiLeaseActive) {
            if ([MwHeadlessAiFollower]::IsAlive() -or $script:HeadlessAiActive) {
                [MwHeadlessAiFollower]::Stop()
                $script:HeadlessAiActive = $false
                $script:HeadlessRoomOwner = ""
                Clear-HeadlessRoomState
                Write-BridgeLog "[HEADLESS-AI] PC lease active -> GitHub /AI yielded to standby (auto-failover)."
            } elseif (-not $script:GhStandbyLogged) {
                $script:GhStandbyLogged = $true
                Write-BridgeLog "[HEADLESS-AI] PC lease active -> GitHub /AI standby until PC stops."
            }
            return
        } elseif ($script:GhStandbyLogged) {
            $script:GhStandbyLogged = $false
            Write-BridgeLog "[HEADLESS-AI] PC lease expired/released -> GitHub /AI taking over 24/7."
        }
    } else {
        Sync-PcAiLease $localGameActive
    }
    if ($localGameActive) {
        if ([MwHeadlessAntiMicGuard]::IsAlive()) { [MwHeadlessAntiMicGuard]::Stop() }
        if ([MwHeadlessAiFollower]::IsAlive() -or $script:HeadlessAiActive) {
            [MwHeadlessAiFollower]::Stop()
            $script:HeadlessAiActive = $false
            $script:HeadlessRoomOwner = ""
            Clear-HeadlessRoomState
            Write-BridgeLog "[HEADLESS-AI] Local MiniGameApp.exe active in room -> switched back to PC IPC."
        }
        return
    }
    # Drain status notifications from headless watcher
    $sawRoomSwitch = $false
    while ($true) {
        $stRaw = [MwHeadlessAiFollower]::DequeueStatus()
        if (-not $stRaw) { break }
        Write-BridgeLog "[HEADLESS-AI] status: $stRaw"
        if ($stRaw -match '"event"\s*:\s*"(room_changed|target_left_room)"') {
            $sawRoomSwitch = $true
            Clear-HeadlessRoomState
            $script:LastHeadlessRetryUtc = [DateTime]::MinValue
        }
    }
    if ([MwHeadlessAiFollower]::IsAlive()) {
        $script:HeadlessAiActive = $true
        $hOwn = [MwHeadlessAiFollower]::GetOwner()
        if ($hOwn) {
            if ($script:HeadlessRoomOwner -and $script:HeadlessRoomOwner -ne $hOwn) {
                Clear-HeadlessRoomState
                $script:LastHeadlessRosterSyncUtc = [DateTime]::MinValue
            }
            $script:HeadlessRoomOwner = $hOwn
            $script:RoomOwner = $hOwn
        }
        Sync-HeadlessRoomRoster $false
        Sync-HeadlessAntiMicGuard
        return
    }
    $script:HeadlessAiActive = $false
    if ([MwHeadlessAntiMicGuard]::IsAlive()) { [MwHeadlessAntiMicGuard]::Stop() }
    if ($sawRoomSwitch) { $script:HeadlessRoomOwner = "" }
    # Wait at least 5s after startup/last local IPC before trying headless follow
    if ((-not $HeadlessOnly) -and $script:LastLocalIpcOkUtc -ne [DateTime]::MinValue -and (($nowU - $script:LastLocalIpcOkUtc).TotalSeconds -lt 5.0) -and $script:LastLocalInRoomUtc -ne [DateTime]::MinValue -and (($nowU - $script:LastLocalInRoomUtc).TotalSeconds -lt 8.0)) {
        return
    }
    if ($script:LastHeadlessRetryUtc -ne [DateTime]::MinValue -and (($nowU - $script:LastHeadlessRetryUtc).TotalSeconds -lt 8.0)) {
        return
    }
    $script:LastHeadlessRetryUtc = $nowU
    $cwExe = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_chatwatch.exe" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_chatwatch.exe" }
    if (-not (Test-Path $cwExe)) { return }
    $okH = [MwHeadlessAiFollower]::Start($cwExe, $script:HeadlessFollowUid, 12000)
    if ($okH) {
        $newOwn = [MwHeadlessAiFollower]::GetOwner()
        if ($script:HeadlessRoomOwner -and $script:HeadlessRoomOwner -ne $newOwn) {
            Clear-HeadlessRoomState
        }
        $script:HeadlessAiActive = $true
        $script:HeadlessRoomOwner = $newOwn
        $script:RoomOwner = $newOwn
        if ($null -ne $script:RoleOverride) {
            $script:IsHost = [bool]$script:RoleOverride
        } else {
            $script:IsHost = (Test-IsOwnerUin $newOwn)
        }
        Write-BridgeLog "[HEADLESS-AI] Connected to room of $($script:HeadlessFollowUid) (owner=$($script:HeadlessRoomOwner), rid=$([MwHeadlessAiFollower]::GetRid()), ym=$([MwHeadlessAiFollower]::GetYouMeChannel()), bot_uin=$([MwHeadlessAiFollower]::GetBotUin()), isHost=$($script:IsHost)) — Phone/Headless /AI READY!"
        Sync-HeadlessRoomRoster $true
        Sync-HeadlessAntiMicGuard
    } else {
        $errH = [MwHeadlessAiFollower]::GetLastErr()
        if ($errH -and $errH -notin @("not_in_room","offline","no_room","connect_failed")) {
            Write-BridgeLog "[HEADLESS-AI] Wait follow $($script:HeadlessFollowUid): $errH"
        }
    }
}

function Poll-HeadlessAiFollower {
    if (-not $script:HeadlessAiActive -or (-not [MwHeadlessAiFollower]::IsAlive())) { return $null }
    $botSelf = [MwHeadlessAiFollower]::GetBotUin()
    for ($tries = 0; $tries -lt 8; $tries++) {
        $rawJ = [MwHeadlessAiFollower]::DequeueChat()
        if (-not $rawJ) { return $null }
        try {
            $obj = $rawJ | ConvertFrom-Json
            if (-not $obj) { continue }
            $cUin = Normalize-MwUid ([string]$obj.uin)
            $cSpk = ([string]$obj.speaker).Trim()
            $cTxt = ([string]$obj.content).Trim()
            if (-not $cTxt) { continue }
            if (-not $cUin -or $cUin -eq "0" -or $cUin.Length -lt 5) { continue }
            if ($botSelf -and $cUin -eq $botSelf) { continue }
            if ([MwHeadlessAiFollower]::IsRecentSelfEcho($cTxt)) { continue }
            if ($cUin -and $cSpk) {
                $cleanSpk = ($cSpk -replace '[\|\r\n]', ' ').Trim()
                if ($cleanSpk) {
                    $RecentPlayers[$cUin] = $cleanSpk
                    $script:HeadlessRoomPlayers[$cUin] = $cleanSpk
                }
            }
            $spkLbl = if ($cSpk) { $cSpk } else { "UID_$cUin" }
            $script:HeadlessChatHistory.Add("[CHAT ${cUin}=${spkLbl}]: $cTxt")
            if ($script:HeadlessChatHistory.Count -gt 30) { $script:HeadlessChatHistory.RemoveAt(0) }
            $script:HeadlessChatCounts[$spkLbl] = $(if ($script:HeadlessChatCounts.ContainsKey($spkLbl)) { [int]$script:HeadlessChatCounts[$spkLbl] + 1 } else { 1 })
            if ($cTxt -match '^\s*/ai(?:\s+(.*))?$') {
                $qPart = if ($Matches[1]) { $Matches[1].Trim() } else { "chào bạn" }
                return @{ ok = $true; result = "$cUin`t$cSpk`t$qPart" }
            }
            return @{ ok = $true; result = "GUARD`t$cUin`t$cSpk`t$cTxt" }
        } catch {}
    }
    return $null
}

function Quote-Lua([string]$s) {
    $e = $s.Replace('\', '\\').Replace("'", "\'").Replace("`r", " ").Replace("`n", " ")
    return "'$e'"
}

function Send-RawRoomChat([string]$rawMsg) {
    if (-not $rawMsg) { return $null }
    if ($script:HeadlessAiActive -and [MwHeadlessAiFollower]::IsAlive()) {
        $okH = [MwHeadlessAiFollower]::SendChat($rawMsg, $true, "")
        return @{ ok = $okH; result = $(if ($okH) { "SENT_HEADLESS_BC" } else { "ERR_HEADLESS" }) }
    }
    $q = Quote-Lua $rawMsg
    $lua = @"
local msg = $q
_G._msr_tBord = false
if not _G._Active_ or not (_G.GameVmSeversList and _G.GameVmSeversList.chat) then
  if InitGameAPI then pcall(InitGameAPI) end
  if GameVmTriggerInit then pcall(GameVmTriggerInit) end
  if GameVMClassSevers and GameVMClassSevers.Singleton then pcall(function() GameVMClassSevers:Singleton() end) end
end
if ScriptSupportTask and ScriptSupportTask.reportTaskToHost and SSTASKID and SSTASKID.HOST_BordCast then
  local ok = pcall(function()
    ScriptSupportTask:reportTaskToHost(SSTASKID.HOST_BordCast, { 'chat', 'sendChat', { msg, 1, 0 } })
  end)
  if ok then return 'SENT_HOST_BC' end
end
return 'NO_CHAT_API'
"@
    return Invoke-IpcEval $lua
}

function Protect-AntiCensor([string]$text, [string]$tag = "#Y") {
    if (-not $text) { return "" }
    $nfc = $text.Normalize([Text.NormalizationForm]::FormC)
    # Thay ky tu Latin dong dang bang Cyrillic (a,c,e,o,p,x) de vuot ca loc local ReplaceFilterString lan loc online,
    # giu nguyen ma mau #cXXXXXX / #Y; khong chen #Y giua tu (Mini World tu go bo #Y truoc khi loc).
    return [regex]::Replace($nfc, '(#c[0-9a-fA-F]{6}|#[A-Za-z]\d*)|([aceopxACEOPX])', {
        param($m)
        if ($m.Groups[1].Success) { return $m.Groups[1].Value }
        switch -CaseSensitive ($m.Groups[2].Value) {
            'a' { return [string][char]0x0430 }
            'c' { return [string][char]0x0441 }
            'e' { return [string][char]0x0435 }
            'o' { return [string][char]0x043E }
            'p' { return [string][char]0x0440 }
            'x' { return [string][char]0x0445 }
            'A' { return [string][char]0x0410 }
            'C' { return [string][char]0x0421 }
            'E' { return [string][char]0x0415 }
            'O' { return [string][char]0x041E }
            'P' { return [string][char]0x0420 }
            'X' { return [string][char]0x0425 }
            default { return $m.Groups[2].Value }
        }
    })
}

$script:AiChatColorTag = "#cffffff"  # mac dinh chu trang (#cffffff) cho de doc; ho tro doi sang den (#c000000) / vang (#Y) / #RRGGBB

function Send-YellowRoomChatChunk([string]$rawTagged) {
    if ($script:HeadlessAiActive -and [MwHeadlessAiFollower]::IsAlive()) {
        $okH = [MwHeadlessAiFollower]::SendChat($rawTagged, $true, "")
        return @{ ok = $okH; result = $(if ($okH) { "SENT_HEADLESS_BC" } else { "ERR_HEADLESS" }) }
    }
    $q = Quote-Lua $rawTagged
    $lua = @"
local msg = $q
-- Tu dong kiem tra truoc bang chinh ReplaceFilterString cua game; neu van dinh ** thi tu chen U+2060 (Word Joiner, khong bi FilterZeroWidthChar xoa)
local function isCensored(s)
  if type(ReplaceFilterString) ~= 'function' then return false end
  local z = (type(FilterZeroWidthChar) == 'function') and FilterZeroWidthChar(s) or s
  local ok, r = pcall(ReplaceFilterString, z)
  return ok and type(r) == 'string' and (r:find('%*%*') ~= nil)
end
if isCensored(msg) then
  local pfx, body = msg:match('^(#c%x%x%x%x%x%x)(.*)$')
  if not pfx then pfx, body = msg:match('^(#[A-Za-z])(.*)$') end
  if not pfx then pfx, body = '', msg end
  local p2 = pfx .. body:gsub('(%S+)', function(w)
    if w:match('^%d+$') or w:match('^#c%x%x%x%x%x%x') or w:match('^#[A-Za-z]') then return w end
    local c1, rest = w:match('^([%z\1-\127\194-\244][\128-\191]*)(.+)$')
    if c1 and rest then return c1 .. '\226\129\160' .. rest end
    return w
  end)
  if not isCensored(p2) then
    msg = p2
  else
    msg = pfx .. body:gsub('(%S+)', function(w)
      if w:match('^%d+$') or w:match('^#c%x%x%x%x%x%x') or w:match('^#[A-Za-z]') then return w end
      local chars = {}
      for ch in w:gmatch('[%z\1-\127\194-\244][\128-\191]*') do chars[#chars+1] = ch end
      return table.concat(chars, '\226\129\160')
    end)
  end
end
_G._msr_tBord = false
if not _G._Active_ or not (_G.GameVmSeversList and _G.GameVmSeversList.chat) then
  if InitGameAPI then pcall(InitGameAPI) end
  if GameVmTriggerInit then pcall(GameVmTriggerInit) end
  if GameVMClassSevers and GameVMClassSevers.Singleton then pcall(function() GameVMClassSevers:Singleton() end) end
end
if ScriptSupportTask and ScriptSupportTask.reportTaskToHost and SSTASKID and SSTASKID.HOST_BordCast then
  local ok = pcall(function()
    ScriptSupportTask:reportTaskToHost(SSTASKID.HOST_BordCast, { 'chat', 'sendChat', { msg, 1, 0 } })
  end)
  if ok then return 'SENT_HOST_BC' end
end
if ClientCurGame and type(ClientCurGame.sendChat) == 'function' then
  _G._mw_ai_self_sent = _G._mw_ai_self_sent or {}
  local cPlain = msg:gsub('#c%x%x%x%x%x%x', ''):gsub('#[A-Za-z]%d*', ''):gsub('\226\129\160', ''):gsub('[\r\n\t]', ' '):match('^%s*(.-)%s*$') or ''
  if cPlain ~= '' then _G._mw_ai_self_sent[cPlain] = os.time() end
  local ok = pcall(function() ClientCurGame:sendChat(msg, 1, 0) end)
  if ok then return 'SENT_CCG' end
end
if RoomInteractiveData and type(RoomInteractiveData.AddRoomChat) == 'function' then
  pcall(function() RoomInteractiveData:AddRoomChat({type='sys_msg', content=msg, id=RoomInteractiveData.msgId}); RoomInteractiveData:UpdateRoomChat() end)
  return 'SENT_RID'
end
return 'NO_CHAT_API'
"@
    return Invoke-IpcEval $lua
}

function Send-LocalClientNotice([string]$taggedMsg) {
    if (-not $taggedMsg) { return $null }
    $q = Quote-Lua $taggedMsg
    $lua = @"
local msg = $q
if RoomInteractiveData and type(RoomInteractiveData.AddRoomChat) == 'function' then
  local nid = (tonumber(RoomInteractiveData.msgId) or 0) + 1
  RoomInteractiveData.msgId = nid
  pcall(function()
    RoomInteractiveData:AddRoomChat({ type = 'sys_msg', content = msg, id = nid })
    if type(RoomInteractiveData.UpdateRoomChat) == 'function' then
      RoomInteractiveData:UpdateRoomChat()
    end
  end)
  return 'LOCAL_RID'
end
return 'NO_RID'
"@
    return Invoke-IpcEval $lua
}

function Send-YellowRoomChat([string]$text) {
    $clean = (($text -replace '\s+', ' ').Trim())
    if ($clean.Length -gt $MaxReplyChars) {
        $cut = $clean.Substring(0, $MaxReplyChars)
        $sp = $cut.LastIndexOf(' ')
        if ($sp -gt [int]($MaxReplyChars * 0.65)) { $cut = $cut.Substring(0, $sp) }
        $clean = $cut.TrimEnd(' ', ',', ';', ':')
    }
    if (-not $clean) { return $null }
    $cTag = if ($script:AiChatColorTag) { $script:AiChatColorTag } else { "#cffffff" }
    $tagged = $cTag + (Protect-AntiCensor $clean $cTag)
    if ([Text.Encoding]::UTF8.GetByteCount($tagged) -le 240) {
        return Send-YellowRoomChatChunk $tagged
    }
    # Neu vuot 240 byte UTF-8 sau khi chen ma mau, tach gon theo ranh gioi tu de khong bao gio bi cat cut.
    $words = $clean -split ' '
    $cur = ""
    $lastRes = $null
    foreach ($w in $words) {
        $cand = if ($cur) { "$cur $w" } else { $w }
        $candTag = $cTag + (Protect-AntiCensor $cand $cTag)
        if ($cur -and [Text.Encoding]::UTF8.GetByteCount($candTag) -gt 240) {
            $lastRes = Send-YellowRoomChatChunk ($cTag + (Protect-AntiCensor $cur $cTag))
            Start-Sleep -Milliseconds 60
            $cur = $w
        } else {
            $cur = $cand
        }
    }
    if ($cur) { $lastRes = Send-YellowRoomChatChunk ($cTag + (Protect-AntiCensor $cur $cTag)) }
    return $lastRes
}

function Invoke-RoomAction([string]$action, [string]$callerUin, [string]$targetSpec, [string]$arg, [string]$arg2) {
    $qArg = Quote-Lua $arg
    $qArg2 = Quote-Lua $arg2
    $qTarget = Quote-Lua $targetSpec
    $cNum = if ($callerUin -match '^\d+$') { $callerUin } else { "0" }
    $initHeader = @"
_G._msr_tBord = false
if not _G._Active_ or not (_G.GameVmSeversList and _G.GameVmSeversList.chat) then
  if InitGameAPI then pcall(InitGameAPI) end
  if GameVmTriggerInit then pcall(GameVmTriggerInit) end
  if GameVMClassSevers and GameVMClassSevers.Singleton then pcall(function() GameVMClassSevers:Singleton() end) end
end
local applied = 0
local function bc(svc, fn, args)
  if ScriptSupportTask and ScriptSupportTask.reportTaskToHost and SSTASKID and SSTASKID.HOST_BordCast then
    local ok, r = pcall(function() return ScriptSupportTask:reportTaskToHost(SSTASKID.HOST_BordCast, { svc, fn, args }) end)
    if ok and r ~= false then applied = applied + 1; return true end
    return false
  end
  return false
end
local function getPos(u, callerUin)
  local ok, rc, x, y, z = pcall(function() return GameVmSeversList.actor:getPosition(u) end)
  if ok and rc == 0 and x and y and z then return x, y, z end
  if u == callerUin and CurMainPlayer and CurMainPlayer.getPosition then
    local ok2, p = pcall(function() return CurMainPlayer:getPosition() end)
    if ok2 and p and p.x and p.y and p.z and (p.x ~= 0 or p.y ~= 0 or p.z ~= 0) then
      return math.floor(p.x / 100), math.floor(p.y / 100), math.floor(p.z / 100)
    end
  end
  return nil, nil, nil
end
local function getTargets(spec, caller)
  local res, seen = {}, {}
  local function add(u)
    u = tonumber(u)
    if u and u > 0 and not seen[u] then seen[u] = true; res[#res+1] = u end
  end
  local specLow = tostring(spec or ''):lower()
  if specLow == 'all' or specLow == 'others' or specLow == 'tat ca' or specLow == 'ca phong' or specLow == 'het' or specLow == 'moi nguoi' or specLow == 'toan bo' then
    local includeSelf = (specLow ~= 'others')
    if includeSelf and caller > 0 then add(caller) end
    if ClientCurGame and ClientCurGame.getNumPlayerBriefInfo then
      local n = ClientCurGame:getNumPlayerBriefInfo() or 0
      for i = 1, n do
        local b = ClientCurGame:getPlayerBriefInfo(i - 1)
        if b and b.uin then
          local u = tonumber(b.uin)
          if includeSelf or u ~= caller then add(u) end
        end
      end
    end
  else
    local u = tonumber(spec)
    if u and u > 0 then add(u) end
  end
  return res
end
local caller = tonumber($cNum) or 0
local targets = getTargets($qTarget, caller)
"@
    switch ($action) {
        "ketban" {
            $lua = @"
$initHeader
if #targets == 0 then return 'ERR_NO_TARGET' end
local myUin = (AccountManager and AccountManager.getUin and tonumber(AccountManager:getUin())) or caller
if not myUin or myUin <= 0 then return 'ERR_NO_UIN' end
if not _G.__mw_boost_orig_OnFriendMsg and type(_G.OnFriendMsg) == 'function' then
  _G.__mw_boost_orig_OnFriendMsg = _G.OnFriendMsg
end
_G.__mw_boost_hook_on = true
_G.OnFriendMsg = function(data)
  if _G.__mw_boost_hook_on and type(data) == 'table' and data.cmd == 'applyed_notify' then
    local fuin = (type(data.baseinfo) == 'table' and data.baseinfo.Uin) or data.from_uin or data.uin or data.src_uin
    local n = tonumber(fuin)
    if n and n > 0 and type(_G.ReqAgreeAddFriend) == 'function' then
      _G.__mw_boost_last = { event='applyed_notify', from_uin=tostring(n), ts=os.time() }
      pcall(_G.ReqAgreeAddFriend, n)
    end
  end
  if type(_G.__mw_boost_orig_OnFriendMsg) == 'function' then
    return _G.__mw_boost_orig_OnFriendMsg(data)
  end
end
if AccountManager and AccountManager.unlistento and AccountManager.listento then
  pcall(AccountManager.unlistento, AccountManager, 'friend.msg')
  pcall(AccountManager.listento, AccountManager, 'friend.msg', _G.OnFriendMsg)
end
local inGame = (ClientCurGame and ClientCurGame.isInGame and ClientCurGame:isInGame()) and true or false
local hostUin = (ClientCurGame and ClientCurGame.getHostUin and tonumber(ClientCurGame:getHostUin())) or 0
local isHost = (inGame and hostUin == myUin)
local taskId = (SSTASKID and SSTASKID.PLAYER_OP_GAMEMSG) or 10106
local cnt = 0
local sentList = {}
for _, u in ipairs(targets) do
  local tu = tonumber(u)
  if tu and tu > 0 and tu ~= myUin then
    local sent = false
    if isHost and ScriptSupportTask and ScriptSupportTask.sendTaskToPlayer then
      local ok1, r1 = pcall(ScriptSupportTask.sendTaskToPlayer, ScriptSupportTask, tu, taskId, { 'applyfriend', myUin })
      sent = (ok1 and r1 == true)
    elseif inGame and ScriptSupportTask and ScriptSupportTask.reportTaskToHost then
      local ok2, r2 = pcall(ScriptSupportTask.reportTaskToHost, ScriptSupportTask, 5, { 'player', 'SendFriendApply', { tu, myUin } })
      sent = (ok2 and r2 == true)
    end
    if sent then
      cnt = cnt + 1
      table.insert(sentList, tu)
    end
  end
end
if #sentList > 0 and threadpool and threadpool.work and type(_G.ReqAgreeAddFriend) == 'function' then
  threadpool:work(function()
    for _, dt in ipairs({3, 5, 8, 10}) do
      threadpool:wait(dt)
      for _, tu in ipairs(sentList) do
        if not (type(_G.IsMyFriend) == 'function' and _G.IsMyFriend(tu)) then
          pcall(_G.ReqAgreeAddFriend, tu)
        end
      end
    end
  end)
end
return (cnt > 0) and ('OK_KETBAN:' .. cnt) or 'ERR_NONE:0'
"@
            return Invoke-IpcEval $lua
        }
        "kick" {
            $lua = @"
$initHeader
if #targets == 0 then return 'ERR_NO_TARGET' end
local cnt = 0
for _, u in ipairs(targets) do
  if u ~= caller then
    local did = false
    if $qArg == 'ban' and type(BlacklistKickPlayer) == 'function' then if pcall(BlacklistKickPlayer, u) then did = true end end
    if type(ConfirmKickPlayer) == 'function' then if pcall(ConfirmKickPlayer, u) then did = true end end
    if ClientCurGame and type(ClientCurGame.kickPlayer) == 'function' then if pcall(function() ClientCurGame:kickPlayer(u) end) then did = true end end
    if did then cnt = cnt + 1 end
  end
end
return (cnt > 0) and ('OK_KICK:' .. cnt) or 'ERR_NONE:0'
"@
            return Invoke-IpcEval $lua
        }
        "clearbag" {
            $lua = "$initHeader`nfor _, u in ipairs(targets) do bc('backpack','clearAllPack',{u}) end; return (applied > 0) and ('OK_CLEARBAG:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "kill" {
            $lua = "$initHeader`nfor _, u in ipairs(targets) do bc('actor','killSelf',{u}) end; return (applied > 0) and ('OK_KILL:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "set_hp" {
            $hp = if ($arg -match '^\d+$') { [Math]::Max(1, [int]$arg) } else { 1 }
            $lua = @"
$initHeader
if #targets == 0 and caller > 0 then targets = {caller} end
for _, u in ipairs(targets) do
  if $hp > 100 then bc('player','setAtt',{u, $hp, 1}) end
  bc('player','setAtt',{u, $hp, 2})
end
return (applied > 0) and ('OK_SETHP:' .. applied) or 'ERR_NONE:0'
"@
            return Invoke-IpcEval $lua
        }
        "heal" {
            $hp = if ($arg -match '^-?\d+$') { $arg } else { "100" }
            $lua = "$initHeader`nif #targets == 0 and caller > 0 then targets = {caller} end; for _, u in ipairs(targets) do bc('actor','addHP',{u, tonumber($hp) or 100}) end; return (applied > 0) and ('OK_HEAL:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "hurt" {
            $dmg = if ($arg -match '^\d+$') { $arg } else { "50" }
            $lua = "$initHeader`nfor _, u in ipairs(targets) do bc('actor','playerHurt',{u, tonumber($dmg) or 50, 0}) end; return (applied > 0) and ('OK_HURT:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "tp_here" {
            $lua = @"
$initHeader
if caller <= 0 or #targets == 0 then return 'ERR_NO_TARGET' end
local x, y, z = getPos(caller, caller)
if x and y and z then
  local cnt = 0
  for _, u in ipairs(targets) do
    if u ~= caller then if bc('player', 'setPosition', { u, x, y, z }) then cnt = cnt + 1 end end
  end
  return (cnt > 0) and ('OK_TP_HERE:' .. cnt) or 'ERR_NONE:0'
end
return 'ERR_NO_POS'
"@
            return Invoke-IpcEval $lua
        }
        "tp_to" {
            $lua = @"
$initHeader
if caller <= 0 or #targets == 0 then return 'ERR_NO_TARGET' end
local dst = targets[1]
local x, y, z = getPos(dst, caller)
if x and y and z then
  return bc('player', 'setPosition', { caller, x, y, z }) and ('OK_TP_TO:' .. dst) or 'ERR_NONE:0'
end
return 'ERR_NO_POS'
"@
            return Invoke-IpcEval $lua
        }
        "tp_home" {
            $lua = "$initHeader`nif #targets == 0 and caller > 0 then targets = {caller} end; for _, u in ipairs(targets) do bc('player','teleportHome',{u}) end; return (applied > 0) and ('OK_HOME:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "rename" {
            $lua = "$initHeader`nif $qArg == '' or #targets == 0 then return 'ERR_ARG' end; for _, u in ipairs(targets) do bc('actor','setnickname',{u, $qArg}) end; return (applied > 0) and ('OK_RENAME:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "fly" {
            $mode = if ($arg -eq "off") { "0" } else { "1" }
            $lua = "$initHeader`nif #targets == 0 and caller > 0 then targets = {caller} end; for _, u in ipairs(targets) do bc('player','changPlayerMoveType',{u, $mode}) end; return (applied > 0) and ('OK_FLY:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "freeze" {
            $allow = if ($arg -eq "off") { "true" } else { "false" }
            $lua = "$initHeader`nfor _, u in ipairs(targets) do bc('player','setActionAttrState',{u, 1, $allow}); bc('player','setActionAttrState',{u, 64, $allow}) end; return (applied > 0) and ('OK_FREEZE:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "run_speed" {
            $spd = if ($arg -match '^\d+(\.\d+)?$') { $arg } else { "20" }
            $lua = "$initHeader`nif #targets == 0 and caller > 0 then targets = {caller} end; for _, u in ipairs(targets) do local v=tonumber($spd) or 20; bc('player','setAtt',{u, v, 10}); bc('player','setAtt',{u, v, 11}) end; return (applied > 0) and ('OK_RUNSPEED:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "jump_power" {
            $jp = if ($arg -match '^\d+(\.\d+)?$') { $arg } else { "20" }
            $lua = "$initHeader`nif #targets == 0 and caller > 0 then targets = {caller} end; for _, u in ipairs(targets) do bc('player','setAtt',{u, tonumber($jp) or 20, 14}) end; return (applied > 0) and ('OK_JUMPPWR:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "launch" {
            $vy = if ($arg -match '^-?\d+(\.\d+)?$') { $arg } else { "3" }
            $vx = if ($arg2 -match '^-?\d+(\.\d+)?$') { $arg2 } else { "0" }
            $lua = "$initHeader`nfor _, u in ipairs(targets) do bc('player','appendSpeed',{u, tonumber($vx) or 0, tonumber($vy) or 3, 0}) end; return (applied > 0) and ('OK_LAUNCH:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "speed" {
            $spd = if ($arg -match '^\d+(\.\d+)?$') { $arg } else { "20" }
            $lua = "$initHeader`nif #targets == 0 and caller > 0 then targets = {caller} end; for _, u in ipairs(targets) do local v=tonumber($spd) or 20; bc('player','setAtt',{u, v, 10}); bc('player','setAtt',{u, v, 11}) end; return (applied > 0) and ('OK_RUNSPEED:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "jump" {
            $lua = "$initHeader`nfor _, u in ipairs(targets) do bc('actor','jumpOnce',{u}) end; return (applied > 0) and ('OK_JUMP:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "shake" {
            $pw = if ($arg -match '^\d+(\.\d+)?$') { $arg } else { "2" }
            $du = if ($arg2 -match '^\d+(\.\d+)?$') { $arg2 } else { "2" }
            $lua = "$initHeader`nfor _, u in ipairs(targets) do bc('player','shakeCamera',{u, tonumber($pw) or 2, tonumber($du) or 2}) end; return (applied > 0) and ('OK_SHAKE:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "vibrate" {
            $lua = "$initHeader`nfor _, u in ipairs(targets) do bc('player','setMobileVibrate',{u}) end; return (applied > 0) and ('OK_VIBRATE:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "buff" {
            $bid = if ($arg -match '^\d+$') { $arg } else { "1" }
            $ticks = if ($arg2 -match '^\d+$') { $arg2 } else { "600" }
            $lua = "$initHeader`nif #targets == 0 and caller > 0 then targets = {caller} end; for _, u in ipairs(targets) do bc('buff','addBuff',{u, tonumber($bid) or 1, 1, tonumber($ticks) or 600}) end; return (applied > 0) and ('OK_BUFF:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "clearbuff" {
            $lua = "$initHeader`nif #targets == 0 and caller > 0 then targets = {caller} end; for _, u in ipairs(targets) do bc('buff','clearAllBuff',{u}) end; return (applied > 0) and ('OK_CLEARBUFF:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "skin" {
            $lua = @"
$initHeader
if #targets == 0 and caller > 0 then targets = {caller} end
for _, u in ipairs(targets) do
  if $qArg == 'reset' or $qArg == '' then
    bc('actor', 'changeCustomModel', { u, 'playerskin_' .. tostring(u) })
    bc('actor', 'recoverinitialModel', { u })
    pcall(function() if GameVmSeversList and GameVmSeversList.actor and GameVmSeversList.actor.recoverinitialModel then GameVmSeversList.actor:recoverinitialModel(u) end end)
    pcall(function() if ChangeModelManager and ChangeModelManager.recoverinitialModel then ChangeModelManager:recoverinitialModel(u) end end)
  elseif tonumber($qArg) then
    bc('actor', 'ChangePlayerSkin', { u, tonumber($qArg) })
  else
    bc('actor', 'changeCustomModel', { u, $qArg })
  end
end
return (applied > 0) and ('OK_SKIN:' .. applied) or 'ERR_NONE:0'
"@
            return Invoke-IpcEval $lua
        }
        "scale" {
            $sc = if ($arg -match '^\d+(\.\d+)?$') { $arg } else { "1" }
            $lua = "$initHeader`nif #targets == 0 and caller > 0 then targets = {caller} end; for _, u in ipairs(targets) do local s=tonumber($sc) or 1; bc('player','setAtt',{u, s, 21}); bc('player','setCheckBoxScale',{u, s}); bc('actor','setBodyEffectScale',{u, s}) end; return (applied > 0) and ('OK_SCALE:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "team" {
            $tid = if ($arg -match '^\d+$') { $arg } else { "1" }
            $lua = "$initHeader`nif #targets == 0 and caller > 0 then targets = {caller} end; for _, u in ipairs(targets) do bc('team','changePlayerTeam',{u, tonumber($tid) or 1}) end; return (applied > 0) and ('OK_TEAM:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "food" {
            $fv = if ($arg -match '^\d+$') { $arg } else { "100" }
            $lua = "$initHeader`nif #targets == 0 and caller > 0 then targets = {caller} end; for _, u in ipairs(targets) do bc('player','setFoodLevel',{u, tonumber($fv) or 100}) end; return (applied > 0) and ('OK_FOOD:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "god" {
            $imm = if ($arg -eq "off") { "false" } else { "true" }
            $lua = "$initHeader`nif #targets == 0 and caller > 0 then targets = {caller} end; for _, u in ipairs(targets) do bc('actor','setImmuneType',{u, 0, $imm}); bc('actor','setImmuneType',{u, 1, $imm}); bc('actor','setImmuneType',{u, 2, $imm}) end; return (applied > 0) and ('OK_GOD:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "act" {
            $aid = if ($arg -match '^\d+$') { $arg } else { "1" }
            $lua = "$initHeader`nif #targets == 0 and caller > 0 then targets = {caller} end; for _, u in ipairs(targets) do bc('player','playAct',{u, tonumber($aid) or 1}) end; return (applied > 0) and ('OK_ACT:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "time" {
            $tv = (Remove-Diacritics ([string]$arg)).ToLower().Trim()
            $hr = if ($tv -match '^\d+$') {
                      $num = [int]$tv
                      if ($num -gt 23) {
                          # Xu ly gia tri kieu tick Minecraft (vd 6000 = sang/trua, 18000 = dem)
                          if ($num -ge 13000) { 22 } elseif ($num -ge 5000) { 12 } else { 8 }
                      } else {
                          [Math]::Min(23, [Math]::Max(0, $num))
                      }
                  }
                  elseif ($tv -match 'night|dark|toi|dem|evening') { 22 }
                  elseif ($tv -match 'noon|trua|midday') { 12 }
                  elseif ($tv -match 'day|sang|ngay|morning|light|sun') { 8 }
                  else { 22 }
            $lua = "$initHeader`nreturn bc('world','setHours',{$hr}) and 'OK_TIME_$hr' or 'ERR'"
            return Invoke-IpcEval $lua
        }
        "weather" {
            $wv = (Remove-Diacritics ([string]$arg)).ToLower().Trim()
            $wCode = if ($wv -match '^\d+$') { [Math]::Min(9, [int]$wv) }
                     elseif ($wv -match 'rain|mua|storm|bao') { 1 }
                     elseif ($wv -match 'snow|tuyet') { 2 }
                     elseif ($wv -match 'clear|nang|sunny|dry|kho|het mua') { 0 }
                     else { 0 }
            $lua = "$initHeader`nreturn bc('world','SetGroupWeather',{0, $wCode}) and 'OK_WEATHER_$wCode' or 'ERR'"
            return Invoke-IpcEval $lua
        }
        "spawn_mob" {
            $mid = [string](Resolve-MobId $arg 3101)
            $rawCnt = if ($arg2 -match '(\d+)') { [int]$Matches[1] } elseif ($arg -match '(?:x|\*)\s*(\d+)$') { [int]$Matches[1] } else { 1 }
            $cnt = [Math]::Min(200, [Math]::Max(1, $rawCnt))
            $lua = @"
$initHeader
local anchor = (#targets > 0) and targets[1] or caller
local x, y, z = getPos(anchor, caller)
if x and y and z then
  local mobId = tonumber($mid) or 3101
  local rem = $cnt
  local total = 0
  local wave = 0
  while rem > 0 do
    local batch = (rem > 20) and 20 or rem
    local ang = wave * 0.9
    local rad = (wave == 0) and 2.0 or (2.0 + (wave % 4) * 1.2)
    local sx = x + math.cos(ang) * rad
    local sz = z + math.sin(ang) * rad
    if bc('world', 'spawnMob', { sx, y, sz, mobId, batch, true }) then
      total = total + batch
    end
    rem = rem - batch
    wave = wave + 1
  end
  return (total > 0) and ('OK_MOB:' .. mobId .. 'x' .. total) or 'ERR_MOB:0'
end
return 'ERR_NO_POS'
"@
            return Invoke-IpcEval $lua
        }
        "spawn_item" {
            $iid = if ($arg -match '^\d+$') { $arg } else { "101" }
            $cnt = if ($arg2 -match '(\d+)') { [Math]::Min(256, [Math]::Max(1, [int]$Matches[1])) } else { 16 }
            $lua = @"
$initHeader
local anchor = (#targets > 0) and targets[1] or caller
local x, y, z = getPos(anchor, caller)
if x and y and z then
  return bc('world', 'spawnItem', { x + 1, y + 1, z + 1, tonumber($iid) or 101, $cnt }) and ('OK_ITEM:' .. $iid .. 'x' .. $cnt) or 'ERR_NONE:0'
end
return 'ERR_NO_POS'
"@
            return Invoke-IpcEval $lua
        }
        "place_block" {
            $bid = if ($arg -match '^\d+$') { $arg } else { "104" }
            $rad = if ($arg2 -match '^\d+$') { [Math]::Min(2, [Math]::Max(0, [int]$arg2)) } else { 0 }
            $lua = @"
$initHeader
local x, y, z = getPos(caller, caller)
if x and y and z then
  local bx, by, bz = math.floor(x) + 2, math.floor(y), math.floor(z)
  for dx = -$rad, $rad do
    for dz = -$rad, $rad do
      bc('block', 'placeBlock', { tonumber($bid) or 104, bx + dx, by, bz + dz, 0 })
    end
  end
  return (applied > 0) and ('OK_PLACE:' .. $bid .. 'r' .. $rad) or 'ERR_NONE:0'
end
return 'ERR_NO_POS'
"@
            return Invoke-IpcEval $lua
        }
        "break_block" {
            $rad = if ($arg -match '^\d+$') { [Math]::Min(3, [Math]::Max(1, [int]$arg)) } else { 1 }
            $lua = @"
$initHeader
local x, y, z = getPos(caller, caller)
if x and y and z then
  local bx, by, bz = math.floor(x), math.floor(y), math.floor(z)
  for dx = -$rad, $rad do
    for dz = -$rad, $rad do
      bc('block', 'destroyBlock', { bx + dx, by, bz + dz, false })
    end
  end
  return (applied > 0) and ('OK_BREAK:r' .. $rad) or 'ERR_NONE:0'
end
return 'ERR_NO_POS'
"@
            return Invoke-IpcEval $lua
        }
        "effect" {
            $eid = if ($arg -match '^\d+$') { $arg } else { "1001" }
            $lua = "$initHeader`nif #targets == 0 and caller > 0 then targets = {caller} end; for _, u in ipairs(targets) do bc('actor','playBodyEffectById',{u, tonumber($eid) or 1001, 1}) end; return (applied > 0) and ('OK_FX:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "void" {
            $lua = "$initHeader`nfor _, u in ipairs(targets) do bc('player','setPosition',{u, 0, -99, 0}) end; return (applied > 0) and ('OK_VOID:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "lock" {
            $lua = "$initHeader`nlocal fl={1,2,4,8,16,32,64,256,2048}; for _, u in ipairs(targets) do for _, f in ipairs(fl) do bc('player','setActionAttrState',{u, f, false}) end end; return (applied > 0) and ('OK_LOCK:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "unlock" {
            $lua = "$initHeader`nlocal fl={1,2,4,8,16,32,64,256,2048}; for _, u in ipairs(targets) do for _, f in ipairs(fl) do bc('player','setActionAttrState',{u, f, true}) end end; return (applied > 0) and ('OK_UNLOCK:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "despawn" {
            $wantMob = if ($arg) { Resolve-MobId $arg 0 } else { 0 }
            $lua = @"
$initHeader
if #targets > 0 then
  for _, u in ipairs(targets) do bc('world','despawnActor',{u}) end
  return (applied > 0) and ('OK_DESPAWN:' .. applied) or 'ERR_NONE:0'
end
local playerSet = {}
if caller > 0 then playerSet[caller] = true end
if ClientCurGame and ClientCurGame.getNumPlayerBriefInfo then
  local pn = ClientCurGame:getNumPlayerBriefInfo() or 0
  for i = 1, pn do
    local b = ClientCurGame:getPlayerBriefInfo(i - 1)
    if b and b.uin then playerSet[tonumber(b.uin)] = true end
  end
end
if World and World.findAllNearActors then
  local x, y, z = getPos(caller, caller)
  if x and y and z then
    local ok, list = pcall(function() return World:findAllNearActors(x * 100, y * 100, z * 100, 3200, 0) end)
    if ok and type(list) == 'table' then
      local cnt = 0
      local filterId = tonumber($wantMob) or 0
      for _, a in ipairs(list) do
        local oid = (type(a)=='userdata' and a.getObjId) and a:getObjId() or tonumber(a)
        if oid and oid > 0 and not playerSet[oid] then
          local matchMob = true
          if filterId > 0 and type(a) == 'userdata' then
            local okId, aid = pcall(function()
              if a.getActorId then return a:getActorId() end
              if a.getConfigId then return a:getConfigId() end
              return nil
            end)
            if okId and aid and tonumber(aid) and tonumber(aid) ~= filterId then matchMob = false end
          end
          if matchMob and bc('world','despawnActor',{oid}) then cnt = cnt + 1 end
        end
      end
      return 'OK_DESPAWN_MOBS:' .. cnt
    end
  end
  return 'ERR_NO_POS'
end
return 'ERR_NO_TARGET'
"@
            return Invoke-IpcEval $lua
        }
        "dog" {
            $lua = "$initHeader`nfor _, u in ipairs(targets) do bc('actor','changeCustomModel',{u, 'mob_3407'}); bc('actor','setnickname',{u, '#RCh\195\179'}); bc('player','playAct',{u, 9}) end; return (applied > 0) and ('OK_DOG:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "morph" {
            $qModel = Quote-Lua (Resolve-MobModel $arg)
            $lua = @"
$initHeader
if #targets == 0 and caller > 0 then targets = {caller} end
local restored = 0
for _, u in ipairs(targets) do
  local before = applied
  if $qModel == 'reset' then
    bc('player','setAtt',{u, 1, 21})
    bc('player','setCheckBoxScale',{u, 1})
    bc('actor','setBodyEffectScale',{u, 1})
    bc('actor','recoverinitialModel',{u})
    bc('actor','changeCustomModel',{u, 'playerskin_' .. tostring(u)})
    bc('player','setActionAttrState',{u, 1, true})
    bc('player','setActionAttrState',{u, 64, true})
    pcall(function() if GameVmSeversList and GameVmSeversList.actor and GameVmSeversList.actor.recoverinitialModel then GameVmSeversList.actor:recoverinitialModel(u) end end)
    pcall(function() if ChangeModelManager and ChangeModelManager.recoverinitialModel then ChangeModelManager:recoverinitialModel(u) end end)
  else
    bc('actor','changeCustomModel',{u, $qModel})
  end
  if applied > before then restored = restored + 1 end
end
return (applied > 0) and ('OK_MORPH:' .. restored .. 'p/' .. applied) or 'ERR_NONE:0'
"@
            return Invoke-IpcEval $lua
        }
        "lose" {
            $lua = "$initHeader`nfor _, u in ipairs(targets) do bc('player','setGameResults',{u, 2}) end; return (applied > 0) and ('OK_LOSE:' .. applied) or 'ERR_NONE:0'"
            return Invoke-IpcEval $lua
        }
        "cage" {
            $bid = if ($arg -match '^\d+$') { $arg } else { "250" }
            $lua = @"
$initHeader
local cnt = 0
for _, u in ipairs(targets) do
  local x, y, z = getPos(u, caller)
  if x and y and z then
    local before = applied
    local bx, by, bz = math.floor(x), math.floor(y), math.floor(z)
    for dx = -1, 1 do
      for dy = 0, 2 do
        for dz = -1, 1 do
          if math.abs(dx) == 1 or math.abs(dz) == 1 or dy == 2 then
            bc('block','placeBlock',{tonumber($bid) or 250, bx+dx, by+dy, bz+dz, 0})
          end
        end
      end
    end
    if applied > before then cnt = cnt + 1 end
  end
end
return (cnt > 0) and ('OK_CAGE:' .. cnt) or 'ERR_NONE:0'
"@
            return Invoke-IpcEval $lua
        }
        "flood" {
            $mid = if ($arg -match '^\d+$') { $arg } else { "3400" }
            $per = if ($arg2 -match '^\d+$') { [Math]::Min(80, [Math]::Max(1, [int]$arg2)) } else { 20 }
            $lua = @"
$initHeader
local n = 0
for _, u in ipairs(targets) do
  local x, y, z = getPos(u, caller)
  if x and y and z then
    for i = 1, $per do
      bc('world','spawnMob',{ x + (i % 7) - 3, y + 1, z + (i % 5) - 2, tonumber($mid) or 3400, 1 })
      bc('world','spawnItem',{ x + (i % 5), y + 2, z + (i % 3), 101, 5 })
    end
    bc('player','shakeCamera',{ u, 6, 3 })
    bc('actor','playBodyEffectById',{ u, 1001, 1 })
    n = n + 1
  end
end
return (applied > 0) and ('OK_FLOOD:' .. applied) or 'ERR_NO_TARGET'
"@
            return Invoke-IpcEval $lua
        }
        "lua_eval" {
            if (-not (Test-IsOwnerUin $callerUin)) { return "ERR_OWNER_ONLY" }
            $code = ([string]$arg).Trim()
            if (-not $code) { return "ERR_EMPTY_LUA" }
            return Invoke-IpcEval $code
        }
        default { return $null }
    }
}

# Bang anh xa ky tu kieu (Unicode homoglyph / small-caps / IPA / Hy Lap / Cyrillic / Latin Extended) thuong gap trong ten Mini World
$script:HomoglyphMap = @{
    [char]0x0111 = 'd'; [char]0x0110 = 'd'; [char]0x018A = 'd'; [char]0x0257 = 'd'; [char]0x0256 = 'd'; [char]0x1D05 = 'd'; [char]0x0501 = 'd'; [char]0x03B4 = 'd'; [char]0x0434 = 'd'; [char]0x0414 = 'd'; [char]0x00F0 = 'd'; [char]0x00D0 = 'd'
    [char]0x0199 = 'k'; [char]0x0198 = 'k'; [char]0x03BA = 'k'; [char]0x039A = 'k'; [char]0x043A = 'k'; [char]0x041A = 'k'; [char]0x1D0B = 'k'; [char]0x049B = 'k'; [char]0x049A = 'k'
    [char]0x03B1 = 'a'; [char]0x0391 = 'a'; [char]0x0430 = 'a'; [char]0x0410 = 'a'; [char]0x1D00 = 'a'; [char]0x0251 = 'a'; [char]0x0252 = 'a'; [char]0x03BB = 'a'; [char]0x0250 = 'a'; [char]0x00E6 = 'a'; [char]0x00C6 = 'a'
    [char]0x0253 = 'b'; [char]0x0181 = 'b'; [char]0x0299 = 'b'; [char]0x03B2 = 'b'; [char]0x0432 = 'b'; [char]0x0412 = 'b'; [char]0x044C = 'b'; [char]0x042C = 'b'; [char]0x0180 = 'b'; [char]0x00DF = 'b'
    [char]0x03F2 = 'c'; [char]0x0441 = 'c'; [char]0x0421 = 'c'; [char]0x1D04 = 'c'; [char]0x0188 = 'c'; [char]0x0255 = 'c'; [char]0x03F9 = 'c'
    [char]0x025B = 'e'; [char]0x03B5 = 'e'; [char]0x0435 = 'e'; [char]0x0415 = 'e'; [char]0x0454 = 'e'; [char]0x0404 = 'e'; [char]0x1D07 = 'e'; [char]0x0258 = 'e'; [char]0x01DD = 'e'; [char]0x044D = 'e'; [char]0x0437 = 'e'; [char]0x03BE = 'e'
    [char]0x0192 = 'f'; [char]0xA730 = 'f'; [char]0x0493 = 'f'
    [char]0x0262 = 'g'; [char]0x0261 = 'g'; [char]0x0260 = 'g'; [char]0x0581 = 'g'; [char]0x018D = 'g'; [char]0x029B = 'g'
    [char]0x029C = 'h'; [char]0x043D = 'h'; [char]0x041D = 'h'; [char]0x04BB = 'h'; [char]0x0266 = 'h'; [char]0x0397 = 'h'; [char]0x0127 = 'h'; [char]0x0126 = 'h'; [char]0x04A3 = 'h'
    [char]0x026A = 'i'; [char]0x03B9 = 'i'; [char]0x0399 = 'i'; [char]0x0456 = 'i'; [char]0x0406 = 'i'; [char]0x0131 = 'i'; [char]0x0457 = 'i'; [char]0xA7AE = 'i'; [char]0x0268 = 'i'
    [char]0x1D0A = 'j'; [char]0x0458 = 'j'; [char]0x0408 = 'j'; [char]0x029D = 'j'; [char]0x025F = 'j'
    [char]0x029F = 'l'; [char]0x2113 = 'l'; [char]0x04CF = 'l'; [char]0x0142 = 'l'; [char]0x0141 = 'l'; [char]0x026B = 'l'; [char]0x026C = 'l'; [char]0x026D = 'l'
    [char]0x1D0D = 'm'; [char]0x0271 = 'm'; [char]0x043C = 'm'; [char]0x041C = 'm'; [char]0x039C = 'm'; [char]0x026F = 'm'
    [char]0x0274 = 'n'; [char]0x0272 = 'n'; [char]0x03B7 = 'n'; [char]0x039D = 'n'; [char]0x043F = 'n'; [char]0x0273 = 'n'; [char]0x0438 = 'n'; [char]0x0439 = 'n'; [char]0x014B = 'n'; [char]0x03C0 = 'n'; [char]0x019E = 'n'
    [char]0x1D0F = 'o'; [char]0x03BF = 'o'; [char]0x039F = 'o'; [char]0x043E = 'o'; [char]0x041E = 'o'; [char]0x00F8 = 'o'; [char]0x00D8 = 'o'; [char]0x0275 = 'o'; [char]0x03C3 = 'o'; [char]0x03B8 = 'o'; [char]0x0398 = 'o'; [char]0x03C6 = 'o'; [char]0x03A6 = 'o'; [char]0x044E = 'o'
    [char]0x1D18 = 'p'; [char]0x03C1 = 'p'; [char]0x0440 = 'p'; [char]0x0420 = 'p'; [char]0x03A1 = 'p'; [char]0x01A5 = 'p'
    [char]0x02A0 = 'q'; [char]0x0566 = 'q'; [char]0x051B = 'q'; [char]0xA7AF = 'q'
    [char]0x0280 = 'r'; [char]0x027D = 'r'; [char]0x027E = 'r'; [char]0x0281 = 'r'; [char]0x0433 = 'r'; [char]0x027C = 'r'; [char]0x044F = 'r'; [char]0x042F = 'r'; [char]0x0279 = 'r'
    [char]0x0455 = 's'; [char]0x0405 = 's'; [char]0xA731 = 's'; [char]0x0282 = 's'; [char]0x017F = 's'; [char]0x03C2 = 's'
    [char]0x01AD = 't'; [char]0x01AC = 't'; [char]0x1D1B = 't'; [char]0x03C4 = 't'; [char]0x03A4 = 't'; [char]0x0442 = 't'; [char]0x0422 = 't'; [char]0x0288 = 't'; [char]0x0167 = 't'; [char]0x0166 = 't'
    [char]0x1D1C = 'u'; [char]0x03C5 = 'u'; [char]0x0289 = 'u'; [char]0x03BC = 'u'; [char]0x028A = 'u'
    [char]0x1D20 = 'v'; [char]0x03BD = 'v'; [char]0x0475 = 'v'; [char]0x0474 = 'v'; [char]0x028B = 'v'
    [char]0x1D21 = 'w'; [char]0x03C9 = 'w'; [char]0x0461 = 'w'; [char]0x0270 = 'w'; [char]0x0448 = 'w'; [char]0x0449 = 'w'; [char]0x051D = 'w'
    [char]0x0445 = 'x'; [char]0x0425 = 'x'; [char]0x03C7 = 'x'; [char]0x03A7 = 'x'; [char]0x00D7 = 'x'
    [char]0x028F = 'y'; [char]0x0443 = 'y'; [char]0x0423 = 'y'; [char]0x04AF = 'y'; [char]0x03B3 = 'y'; [char]0x045E = 'y'; [char]0x0447 = 'y'; [char]0x01B4 = 'y'
    [char]0x1D22 = 'z'; [char]0x0290 = 'z'; [char]0x0291 = 'z'; [char]0x0396 = 'z'; [char]0x01B6 = 'z'
}

function Remove-Diacritics([string]$s) {
    if (-not $s) { return "" }
    # Bo ma mau Mini World (#cRRGGBB, #R, #Y...) truoc khi chuan hoa ten
    $s = $s -replace '#c[0-9A-Fa-f]{6}', '' -replace '#[A-Za-z]\d*', ''
    # FormKD chuyen ca chu toan hoc/in dam/fullwidth/chi so tren-duoi ve ASCII goc
    $nf = $s.Normalize([Text.NormalizationForm]::FormKD)
    $sb = New-Object Text.StringBuilder
    foreach ($ch in $nf.ToCharArray()) {
        if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($ch) -eq [Globalization.UnicodeCategory]::NonSpacingMark) { continue }
        if ($script:HomoglyphMap.ContainsKey($ch)) {
            [void]$sb.Append($script:HomoglyphMap[$ch])
        } else {
            [void]$sb.Append($ch)
        }
    }
    return $sb.ToString()
}

function Normalize-NameKey([string]$s) {
    if (-not $s) { return "" }
    return (((Remove-Diacritics $s).ToLower() -replace '[^a-z0-9 ]', ' ') -replace '\s+', ' ').Trim()
}

function Get-TelexStripVariant([string]$normKey) {
    # Sua nhanh loi go Telex thuong gap (vd: "k as" -> "k a", "linhf" -> "linh")
    if (-not $normKey) { return "" }
    $fixed = ($normKey -replace '(?<=[aeiouy])[sfrxj]\b', '') -replace '\s+', ' '
    return $fixed.Trim()
}

function Get-VnPhoneticKey([string]$normKey) {
    # Chuan hoa am tieng Viet tuong duong (vd: "vit kho" <-> "zit kho", "phuc" <-> "fuc", "giang" <-> "jang")
    if (-not $normKey) { return "" }
    $k = $normKey
    $k = $k -replace '\bgi', 'z' -replace '\bph', 'f' -replace '\bqu', 'w' -replace '\b([vdj])', 'z' -replace '\bc(?=[aou])', 'k'
    return $k
}

function Get-LevenshteinDistance([string]$a, [string]$b) {
    $la = $a.Length; $lb = $b.Length
    if ($la -eq 0) { return $lb }
    if ($lb -eq 0) { return $la }
    if ([Math]::Abs($la - $lb) -gt 2) { return 3 }
    $prev = New-Object int[] ($lb + 1)
    $curr = New-Object int[] ($lb + 1)
    for ($j = 0; $j -le $lb; $j++) { $prev[$j] = $j }
    for ($i = 1; $i -le $la; $i++) {
        $curr[0] = $i
        $ca = $a[$i - 1]
        for ($j = 1; $j -le $lb; $j++) {
            $cost = if ($ca -eq $b[$j - 1]) { 0 } else { 1 }
            $d1 = $prev[$j] + 1
            $d2 = $curr[$j - 1] + 1
            $d3 = $prev[$j - 1] + $cost
            $m = if ($d1 -lt $d2) { $d1 } else { $d2 }
            $curr[$j] = if ($m -lt $d3) { $m } else { $d3 }
        }
        $tmp = $prev; $prev = $curr; $curr = $tmp
    }
    return $prev[$lb]
}

$script:CustomBadWordsPath = Join-Path $script:BridgeDir "mw_ai_badwords.json"
$script:CustomBadWords = New-Object System.Collections.Generic.List[string]
function Load-CustomBadWords {
    $script:CustomBadWords.Clear()
    foreach ($cand in @($script:CustomBadWordsPath, "C:\Users\PC\Desktop\mw_bot_cpp\mw_ai_badwords.json")) {
        if ($cand -and (Test-Path $cand)) {
            try {
                $j = ([IO.File]::ReadAllText($cand, [Text.Encoding]::UTF8)) | ConvertFrom-Json
                if ($j -and $j.words) {
                    foreach ($w in $j.words) {
                        $ws = ([string]$w).Trim()
                        if ($ws -and (-not $script:CustomBadWords.Contains($ws))) { $script:CustomBadWords.Add($ws) }
                    }
                }
                break
            } catch {}
        }
    }
}
function Save-CustomBadWords {
    try {
        $json = (@{ words = @($script:CustomBadWords) } | ConvertTo-Json -Depth 3)
        $tmp = $script:CustomBadWordsPath + ".tmp"
        [IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -Path $tmp -Destination $script:CustomBadWordsPath -Force
    } catch {}
}
Load-CustomBadWords

function Get-GuardNormalizedText([string]$raw) {
    # Go lop nguy trang: I on -> lon, d.m / ddr m -> dm, m1nh ch0, l ồ n, ky tu Cyrillic/zero-width
    if (-not $raw) { return "" }
    # Bo ky tu vo hinh + chuyen homoglyph Cyrillic sang Latin
    $pre = $raw -replace '[\u200B-\u200F\u2060\uFEFF\u034F]', ''
    $pre = $pre.Replace([char]0x0430,'a').Replace([char]0x0435,'e').Replace([char]0x043E,'o').Replace([char]0x0440,'p').Replace([char]0x0441,'c').Replace([char]0x0445,'x')
    $pre = $pre.Replace([char]0x0410,'A').Replace([char]0x0415,'E').Replace([char]0x041E,'O').Replace([char]0x0420,'P').Replace([char]0x0421,'C').Replace([char]0x0425,'X')
    # Phat hien rieng kieu dung chu I hoa / | / 1 thay chu l truoc nguyen am hoac o/ô/ồ/i/ì (VD: "I ồn", "I on", "1 ồn", "| ồn")
    $pre = [regex]::Replace($pre, '(?<=^|[\s\p{P}])(?:I|\||1)\s*(?=[oôồốổỗộòóỏõọ0iìíỉĩị])', 'l')
    $s = (Remove-Diacritics $pre).ToLower()
    $s = $s.Replace('0', 'o').Replace('1', 'i').Replace('3', 'e').Replace('4', 'a').Replace('5', 's').Replace('7', 't').Replace('@', 'a').Replace('$', 's').Replace('!', 'i')
    # Gop chu cai bi tach bang cham/gach/gach cheo (d.m, c.a.c, l_o_n)
    $collapsedDots = ($s -replace '(?<=[a-z])[\.\-_,/\\|]+(?=[a-z])', '') -replace '[^a-z0-9 ]', ' '
    # Rut gon ky tu lap >= 3 (nguuuu -> ngu) va double o giua kieu ddr -> dr
    $collapsedDots = ($collapsedDots -replace '([a-z])\1{2,}', '$1') -replace '\bddr\b', 'dr' -replace '\s+', ' '
    return $collapsedDots.Trim()
}

function Test-GuardInstantToxic([string]$rawTxt, [string]$normTxt) {
    if (-not $rawTxt) { return $null }
    # 0. Danh sach tu cam tuy chinh cua chu phong
    if ($script:CustomBadWords.Count -gt 0) {
        $rawL = $rawTxt.ToLower()
        $nrmL = if ($normTxt) { $normTxt.ToLower() } else { "" }
        foreach ($cw in $script:CustomBadWords) {
            $cwL = $cw.ToLower()
            $cwN = (Remove-Diacritics $cwL)
            if ($rawL.Contains($cwL) -or ($nrmL -and $cwN -and $nrmL.Contains($cwN))) {
                return @{ toxic = $true; reason = "từ cấm '$cw'" }
            }
        }
    }
    # 1. Khop truc tiep tu tuc co dau / viet tat / cum tuc / vung mien
    if ($rawTxt -match $GuardRegex) {
        return @{ toxic = $true; reason = "ngôn từ thô tục / xúc phạm" }
    }
    # 2. Phat hien tach khoang trang / homoglyph I->l cho tu nang (I ồn, l ồ n, c ặ c, đ ị t, đ ụ, đ é o, d m, d c m, v c l)
    $preRaw = ($rawTxt -replace '[\u200B-\u200F\u2060\uFEFF\u034F]', '')
    if ($preRaw -cmatch '(?<=^|\s)(?:I|\||1)\s*[oôồốổỗộòóỏõọ0]\s*[nNzZ](?=$|\s|\p{P})' -or $preRaw -match '(?i)(?<=^|\s)l\s+[oôồốổỗộòóỏõọ0]\s*[nNzZ](?=$|\s|\p{P})' -or $preRaw -match '(?i)(?<=^|\s)l\s*[ôồ0]\s*[nNzZ](?=$|\s|\p{P})' -or $preRaw -match '(?i)(?<=^|\s)l\s*[oôồ0]\s*z(?=$|\s|\p{P})') {
        return @{ toxic = $true; reason = "lách từ thô tục" }
    }
    if ($preRaw -match '(?i)(?:^|\s)(?:l[\s\.\-_]+o[\s\.\-_]+n|l[\s\.\-_]+ồ[\s\.\-_]+n|c[\s\.\-_]+ặ[\s\.\-_]+c|c[\s\.\-_]+a[\s\.\-_]+c|đ[\s\.\-_]+ị[\s\.\-_]+t|d[\s\.\-_]+i[\s\.\-_]+t|đ[\s\.\-_]+ụ|đ[\s\.\-_]+é[\s\.\-_]+o|d[\s\.\-_]+m|d[\s\.\-_]+c[\s\.\-_]+m|d[\s\.\-_]+k[\s\.\-_]+m|v[\s\.\-_]+c[\s\.\-_]+l|c[\s\.\-_]+l[\s\.\-_]+m|d+[\s\.\-_]*r[\s\.\-_]+m|đ[\s\.\-_]*r[\s\.\-_]+m)(?=$|\s|\p{P})') {
        return @{ toxic = $true; reason = "lách từ thô tục" }
    }
    # 3. Khop tren van ban da go nguy trang (d.m, m1nh ch0, ddr m, I on -> lon)
    $GuardObfRx = '(?i)\b(dm|dmm|dcm|dcmm|dkm|dkmm|dr m|vcl|vkl|vcc|vl|clm|clmm|clgt|cmn|cmm|cmnr|cc|cl|db|djt|dyt|loz|lzz|lz|du ma|du me|dit me|dit con|oc cho|oc lon|oc bo|oc cut|nao cho|nao tan|suc vat|suc sinh|cho de|me may|bo may|mat day|vo hoc|re rach|chet me|cut me|bien me|cam mom|ngam mom|con di|con pho|lam di|thang cho|con cho|do cho|dau buoi|dau cac|bu buom|bu cu|bu ku|bu cac|bu lon|con ku|con cu|ri tinh|tinh trung|xuat tinh|suc cac|thu dam|an cut|nhu cut|vai cut|vai dai|cuc cut|backy|bac ky|bac ki|parky|namky|nam ky|nam ki|cali|calicon|ba que|3 que|phan dong|minh tuat|tuat minh|minh cau|cau minh|minh cho|cho minh|minh ngu|ngu minh|minh beu|minh rac|minh phe|minh dan|minh lo|nhu c|nhu l|cai l|cai c|cai db|vai l|vai c|fuck|bitch|shit)\b'
    if ($normTxt -and $normTxt -match $GuardObfRx) {
        return @{ toxic = $true; reason = "ngôn từ thô tục / xúc phạm" }
    }
    # Kiem tra rieng "lon" sau khi thay I hoa -> l (chi bat khi ban goc co chu I hoa / | / 1 + on, tranh bat "lon nuoc" / "lớn")
    if ($preRaw -cmatch '(?:^|\s)(?:I|\||1)\s*[oôồốổỗộòóỏõọ0]n(?=$|\s|\p{P})') {
        return @{ toxic = $true; reason = "lách từ thô tục" }
    }
    return $null
}

function Strip-TargetFillers([string]$s) {
    if (-not $s) { return "" }
    $cur = $s.Trim()
    for ($i = 0; $i -lt 4; $i++) {
        $n = (Remove-Diacritics $cur).ToLower().Trim()
        if ($n -match '^(?:cho|cua|len|vao|voi|toi|den|ve|thang|con|ban|ong|ba|anh|em|chi|be|nho|dua|nguoi|ng|ten|nick|acc|uid|id)\s+(.+)$') {
            $sp = $cur.IndexOf(' ')
            if ($sp -gt 0 -and $sp + 1 -lt $cur.Length) { $cur = $cur.Substring($sp + 1).Trim() } else { break }
        } else { break }
    }
    return $cur
}

function Resolve-TargetUid([string]$spec, [string]$rosterText, [hashtable]$recentMap, [bool]$didHydrate = $false) {
    if (-not $spec) { return "" }
    $t = $spec.Trim()
    if ($t -match '^\d{5,}$') { return Normalize-MwUid $t }
    $stripped = Strip-TargetFillers $t
    if ($stripped -and $stripped -match '^\d{5,}$') { return Normalize-MwUid $stripped }

    $rawNeedle = (($t -replace '[\u200B-\u200F\u2060\uFEFF]', '').ToLower() -replace '\s+', ' ').Trim()
    $rawNeedleNoSp = $rawNeedle -replace ' ', ''
    $needle = Normalize-NameKey $t
    if (-not $needle -and (-not $rawNeedle)) { return "" }
    $needleNoSp = $needle -replace ' ', ''
    $telexAlt = Get-TelexStripVariant $needle
    $telexNoSp = $telexAlt -replace ' ', ''
    $phonNeedle = Get-VnPhoneticKey $needle

    # Uu tien nguoi DANG TRONG PHONG (inRoom=true) truoc nguoi vua roi phong (inRoom=false)
    $normPool = @()
    $seenUid = New-Object System.Collections.Generic.HashSet[string]
    $hasPlaceholderInRoom = $false
    if ($rosterText) {
        foreach ($entry in ($rosterText -split '\|')) {
            $ep = $entry -split '=', 2
            if ($ep.Length -eq 2 -and $ep[0] -match '^\d{5,}$') {
                $u0 = Normalize-MwUid $ep[0]
                $origNm = ([string]$ep[1]).Trim()
                if ($origNm -match '^UID_\d+$') { $hasPlaceholderInRoom = $true; continue }
                if ($seenUid.Add($u0)) {
                    $rawNm = (($origNm -replace '[\u200B-\u200F\u2060\uFEFF]', '').ToLower() -replace '\s+', ' ').Trim()
                    $nm = Normalize-NameKey $origNm
                    $normPool += ,@($u0, $nm, ($nm -replace ' ', ''), $true, (Get-VnPhoneticKey $nm), $rawNm, ($rawNm -replace ' ', ''))
                }
            }
        }
    }
    if ($recentMap) {
        foreach ($k in $recentMap.Keys) {
            if ([string]$k -match '^\d{5,}$') {
                $u0 = Normalize-MwUid ([string]$k)
                $origNm = ([string]$recentMap[$k]).Trim()
                if ($origNm -match '^UID_\d+$') { continue }
                if ($seenUid.Add($u0)) {
                    $rawNm = (($origNm -replace '[\u200B-\u200F\u2060\uFEFF]', '').ToLower() -replace '\s+', ' ').Trim()
                    $nm = Normalize-NameKey $origNm
                    $normPool += ,@($u0, $nm, ($nm -replace ' ', ''), $false, (Get-VnPhoneticKey $nm), $rawNm, ($rawNm -replace ' ', ''))
                }
            }
        }
    }

    # Cham diem xep hang: diem cang cao khop cang chuan (trong phong +1000)
    $bestUid = ""
    $bestScore = 0
    $needleTokens = @($needle -split ' ' | Where-Object { $_ })
    foreach ($p in $normPool) {
        $u = $p[0]; $nm = $p[1]; $noSp = $p[2]; $inRoom = $p[3]; $phonNm = $p[4]; $rawNm = $p[5]; $rawNoSp = $p[6]
        if (-not $nm -and (-not $rawNm)) { continue }
        $score = 0
        # Pass 0: Khop Unicode/ky tu dac biet nguyen ban (vd: CJK, bieu tuong, ★@@...)
        if ($rawNeedle -and ($rawNm -eq $rawNeedle -or ($rawNeedleNoSp.Length -ge 2 -and $rawNoSp -eq $rawNeedleNoSp))) {
            $score = 560
        } elseif ($needle -and ($nm -eq $needle -or ($needleNoSp.Length -ge 2 -and $noSp -eq $needleNoSp))) {
            $score = 500
        } elseif ($rawNeedleNoSp.Length -ge 2 -and ($rawNm.StartsWith($rawNeedle) -or $rawNoSp.StartsWith($rawNeedleNoSp))) {
            $score = 450 - [Math]::Min(60, [Math]::Abs($rawNoSp.Length - $rawNeedleNoSp.Length))
        } elseif ($needleNoSp.Length -ge 2 -and ($nm.StartsWith($needle) -or $noSp.StartsWith($needleNoSp) -or $nm -match ("(^| )" + [regex]::Escape($needle) + "( |$)"))) {
            $score = 420 - [Math]::Min(60, [Math]::Abs($noSp.Length - $needleNoSp.Length))
        } elseif ($rawNeedleNoSp.Length -ge 2 -and ($rawNm.Contains($rawNeedle) -or $rawNoSp.Contains($rawNeedleNoSp))) {
            $score = 380 - [Math]::Min(60, [Math]::Abs($rawNoSp.Length - $rawNeedleNoSp.Length))
        } elseif ($needleNoSp.Length -ge 2 -and ($nm.Contains($needle) -or $noSp.Contains($needleNoSp))) {
            $score = 350 - [Math]::Min(60, [Math]::Abs($noSp.Length - $needleNoSp.Length))
        } elseif ($telexAlt -and $telexAlt -ne $needle) {
            if ($nm -eq $telexAlt -or ($telexNoSp.Length -ge 2 -and $noSp -eq $telexNoSp)) { $score = 330 }
            elseif ($telexNoSp.Length -ge 2 -and ($nm.Contains($telexAlt) -or $noSp.Contains($telexNoSp))) { $score = 290 }
        }
        if ($score -eq 0 -and $phonNeedle.Length -ge 3 -and $phonNm) {
            if ($phonNm -eq $phonNeedle) { $score = 270 }
            elseif ($phonNm.Contains($phonNeedle)) { $score = 240 }
        }
        if ($score -eq 0 -and $needleTokens.Count -ge 2 -and $nm) {
            $allOk = $true
            foreach ($tk in $needleTokens) { if (-not $nm.Contains($tk)) { $allOk = $false; break } }
            if ($allOk) { $score = 220 }
        }
        if ($score -eq 0 -and $needleNoSp.Length -ge 4 -and $nm) {
            $maxDist = if ($needleNoSp.Length -ge 6) { 2 } else { 1 }
            if ((Get-LevenshteinDistance $needleNoSp $noSp) -le $maxDist) {
                $score = 200
            } else {
                foreach ($pt in ($nm -split ' ')) {
                    if ($pt.Length -ge 4 -and (Get-LevenshteinDistance $needleNoSp $pt) -le 1) {
                        $score = 180; break
                    }
                }
            }
        }
        if ($score -gt 0) {
            $totalScore = $score + $(if ($inRoom) { 1000 } else { 0 })
            if ($totalScore -gt $bestScore) {
                $bestScore = $totalScore
                $bestUid = $u
            }
        }
    }
    if ($bestUid) { return $bestUid }
    if ($stripped -and $stripped -ne $t) {
        $subUid = Resolve-TargetUid $stripped $rosterText $recentMap $didHydrate
        if ($subUid) { return $subUid }
    }
    # Pass 2: Neu dang Headless va chua hydrate het ten that trong phong, hydrate ngay roi tim lai
    if ((-not $didHydrate) -and $script:HeadlessAiActive -and [MwHeadlessAiFollower]::IsAlive()) {
        $needHyd = $hasPlaceholderInRoom
        if (-not $needHyd -and $script:HeadlessRoomPlayers) {
            foreach ($hv in $script:HeadlessRoomPlayers.Values) {
                if ([string]$hv -match '^UID_\d+$') { $needHyd = $true; break }
            }
        }
        try {
            if ($needHyd -or (-not $rosterText)) {
                Sync-HeadlessRoomRoster $true
                if ($script:HeadlessRoomPlayers.Count -gt 0) {
                    Hydrate-HeadlessRoomNicks (@($script:HeadlessRoomPlayers.Keys))
                    $freshR = (@($script:HeadlessRoomPlayers.GetEnumerator() | ForEach-Object { "$($_.Key)=$([string]$_.Value -replace '[\|\r\n]', ' ')" }) -join '|')
                    if ($freshR) {
                        $retryUid = Resolve-TargetUid $t $freshR $RecentPlayers $true
                        if ($retryUid) { return $retryUid }
                    }
                }
            }
        } catch {}
    }
    # Pass 3: Tra trong kho 6,650+ acc mw_alts_db.json (cho nguoi ngoai phong hoac ten da luu)
    if (-not $didHydrate) {
        try {
            if ($AltsDbPath -and (Test-Path $AltsDbPath)) {
                $qDb = if ($stripped) { $stripped } else { $t }
                if ($qDb.Length -ge 2) {
                    $dbUid = [MwAltsFastIndex]::FindUidByName($AltsDbPath, $qDb)
                    if ($dbUid -and $dbUid -match '^\d{5,12}$') { return (Normalize-MwUid $dbUid) }
                }
            }
        } catch {}
    }
    return ""
}

$script:MobMap = @{
    'ga' = 3400; 'vit' = 3400; 'cuu' = 3401; 'de' = 3401; 'bo' = 3402; 'trau' = 3402;
    'lon' = 3403; 'heo' = 3403; 'soi' = 3404; 'cao' = 3404; 'meo' = 3405;
    'gau truc' = 3406; 'gau' = 3406; 'cho' = 3407; 'cun' = 3407; 'da nhan' = 3101;
    'khung long' = 3410; 'rong' = 3410; 'quai' = 3101; 'quai vat' = 3101;
    'monster' = 3101; 'zombie' = 3101; 'xac song' = 3101; 'nguoi rung' = 3101
}
function Resolve-MobId([string]$raw, [int]$default = 3101) {
    if (-not $raw) { return $default }
    $s = (Remove-Diacritics ([string]$raw)).ToLower().Trim()
    if ($s -match '(\d{3,5})') { return [int]$Matches[1] }
    $s = ($s -replace '[_\-]+', ' ').Trim()
    if ($script:MobMap.ContainsKey($s)) { return [int]$script:MobMap[$s] }
    foreach ($k in $script:MobMap.Keys) { if ($k.Contains(' ') -and $s.Contains($k)) { return [int]$script:MobMap[$k] } }
    foreach ($k in $script:MobMap.Keys) { if ($s.Contains($k)) { return [int]$script:MobMap[$k] } }
    return $default
}
function Resolve-MobModel([string]$raw) {
    $s = (Remove-Diacritics ([string]$raw)).ToLower().Trim()
    if (-not $s -or $s -match '^(reset|khoi phuc|khoi phun|binh thuong|nguoi|ban dau|mac dinh|goc|default|normal|human|nhu cu|tro lai|hinh dang cu)$') { return 'reset' }
    return 'mob_' + (Resolve-MobId $raw 3101)
}

function Normalize-MwUid([string]$uid) {
    $u = ($uid -replace '\D', '')
    if ($u.Length -eq 9) { return "1$u" }
    return $u
}

function Test-IsOwnerUin([string]$u) {
    $nu = Normalize-MwUid $u
    if (-not $nu) { return $false }
    if ($nu -eq $OwnerUin) { return $true }
    if ($script:LocalClientUin -and $nu -eq $script:LocalClientUin) { return $true }
    return $false
}

function Get-ActiveOwnerUin {
    if ($script:LocalClientUin -and $script:LocalClientUin -match '^\d{5,}$') { return $script:LocalClientUin }
    return $OwnerUin
}

function Get-OwnerDisplayName([string]$fallback = "") {
    if ($fallback -and $fallback.Trim() -and $fallback -notmatch '^UID_\d+$') {
        $f = ($fallback -replace '[\r\n\t\u2060]', ' ' -replace '#c[0-9a-fA-F]{6}', '' -replace '#[A-Za-z]', '').Trim()
        if ($f) { return $f }
    }
    if ($script:LocalClientNick -and $script:LocalClientNick.Trim() -and $script:LocalClientNick -notmatch '^UID_\d+$') {
        $ln = ($script:LocalClientNick -replace '[\r\n\t\u2060]', ' ' -replace '#c[0-9a-fA-F]{6}', '' -replace '#[A-Za-z]', '').Trim()
        if ($ln) { return $ln }
    }
    $ownU = Get-ActiveOwnerUin
    if ($ownU -and $RecentPlayers -and $RecentPlayers.ContainsKey($ownU)) {
        $rn = ([string]$RecentPlayers[$ownU] -replace '[\r\n\t\u2060]', ' ' -replace '#c[0-9a-fA-F]{6}', '' -replace '#[A-Za-z]', '').Trim()
        if ($rn -and $rn -notmatch '^UID_\d+$') { return $rn }
    }
    return "Minhhh&"
}

function Format-TaggedRoster([string]$rosterText) {
    if (-not $rosterText) { return "(khong co)" }
    $tagged = New-Object System.Collections.Generic.List[string]
    foreach ($entry in ($rosterText -split '\|')) {
        if (-not $entry) { continue }
        $ep = $entry -split '=', 2
        if ($ep.Length -eq 2) {
            $eu = Normalize-MwUid $ep[0]
            $lbl = if (Test-IsOwnerUin $eu) { "[CHỦ NHÂN]" } else { "[KHÁCH]" }
            $tagged.Add("$lbl $eu=$($ep[1])")
        } else {
            $tagged.Add($entry)
        }
    }
    if ($tagged.Count -eq 0) { return "(khong co)" }
    return ($tagged -join ' | ')
}

function Format-TaggedChat([string]$chatText) {
    if (-not $chatText -or $chatText -eq "(khong co)") { return "(khong co)" }
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($ln in ($chatText -split "`n")) {
        if ($ln -match '^\[CHAT\s+(\d+)=([^\]]*)\]:\s*(.*)$') {
            $cu = Normalize-MwUid $Matches[1]
            $lbl = if (Test-IsOwnerUin $cu) { "CHỦ NHÂN" } else { "KHÁCH" }
            $out.Add("[$lbl $cu=$($Matches[2])]: $($Matches[3])")
        } else {
            $out.Add($ln)
        }
    }
    return ($out -join "`n")
}


# Compiled C# O(1) hash index cho kho acc trung (~5900+ acc): nap + index ~110ms (nhanh gap 35x PS5 foreach), tra cuu <0.1ms!
try { Add-Type -AssemblyName System.Web.Extensions -ErrorAction SilentlyContinue } catch {}
if (-not ([System.Management.Automation.PSTypeName]'MwAltsFastIndex').Type) {
    Add-Type -ReferencedAssemblies @("System.Web.Extensions") -TypeDefinition @'
using System;
using System.Collections;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using System.Web.Script.Serialization;

public static class MwAltsFastIndex {
    private static Dictionary<string, string> _nickByUid = new Dictionary<string, string>();
    private static Dictionary<string, List<string>> _prevNicksByUid = new Dictionary<string, List<string>>();
    private static Dictionary<string, List<string>> _ipsByUid = new Dictionary<string, List<string>>();
    private static Dictionary<string, List<string>> _devsByUid = new Dictionary<string, List<string>>();
    private static Dictionary<string, List<string>> _byIp = new Dictionary<string, List<string>>();
    private static Dictionary<string, List<string>> _byDev = new Dictionary<string, List<string>>();
    private static DateTime _mtimeUtc = DateTime.MinValue;
    private static DateTime _checkedAtUtc = DateTime.MinValue;
    private static int _total = 0;

    private static string FoldAsciiName(string s) {
        if (string.IsNullOrEmpty(s)) return "";
        string norm = s.Replace('\u0111', 'd').Replace('\u0110', 'D').Normalize(NormalizationForm.FormD);
        var sb = new StringBuilder(norm.Length);
        bool lastSp = true;
        for (int i = 0; i < norm.Length; i++) {
            char ch = norm[i];
            if (CharUnicodeInfo.GetUnicodeCategory(ch) == UnicodeCategory.NonSpacingMark) continue;
            char lc = char.ToLowerInvariant(ch);
            if ((lc >= 'a' && lc <= 'z') || (lc >= '0' && lc <= '9')) {
                sb.Append(lc);
                lastSp = false;
            } else if (!lastSp) {
                sb.Append(' ');
                lastSp = true;
            }
        }
        return sb.ToString().Trim();
    }

    private static void AddMap(Dictionary<string, List<string>> map, string key, string val) {
        List<string> list;
        if (!map.TryGetValue(key, out list)) {
            list = new List<string>(2);
            map[key] = list;
        }
        list.Add(val);
    }

    public static int EnsureLoaded(string path, double minReloadSec) {
        if (string.IsNullOrEmpty(path) || !File.Exists(path)) return _total;
        DateTime now = DateTime.UtcNow;
        if (_total > 0 && (now - _checkedAtUtc).TotalSeconds < minReloadSec) return _total;
        _checkedAtUtc = now;
        try {
            DateTime mt = File.GetLastWriteTimeUtc(path);
            if (_total > 0 && mt <= _mtimeUtc) return _total;
            string raw = File.ReadAllText(path, Encoding.UTF8);
            var ser = new JavaScriptSerializer();
            ser.MaxJsonLength = 67108864;
            var root = ser.DeserializeObject(raw) as IDictionary<string, object>;
            if (root == null) return _total;

            var nickByUid = new Dictionary<string, string>(root.Count);
            var prevNicksByUid = new Dictionary<string, List<string>>(root.Count);
            var ipsByUid = new Dictionary<string, List<string>>(root.Count);
            var devsByUid = new Dictionary<string, List<string>>(root.Count);
            var byIp = new Dictionary<string, List<string>>(root.Count);
            var byDev = new Dictionary<string, List<string>>(root.Count);

            foreach (var kv in root) {
                string u = kv.Key;
                var v = kv.Value as IDictionary<string, object>;
                if (v == null) continue;
                object oNick;
                if (v.TryGetValue("nick", out oNick) && oNick != null) {
                    string ns = oNick.ToString();
                    if (ns.Length > 0) nickByUid[u] = ns;
                }
                object oPrevNicks;
                if (v.TryGetValue("prev_nicks", out oPrevNicks) && oPrevNicks is IEnumerable) {
                    List<string> pns = null;
                    foreach (object pn in (IEnumerable)oPrevNicks) {
                        if (pn == null) continue;
                        string s = pn.ToString();
                        if (s.Length > 0) {
                            if (pns == null) pns = new List<string>(2);
                            pns.Add(s);
                        }
                    }
                    if (pns != null) prevNicksByUid[u] = pns;
                }
                List<string> uIps = null;
                List<string> uDevs = null;
                object oIp;
                if (v.TryGetValue("ip", out oIp) && oIp != null) {
                    string s = oIp.ToString();
                    if (s.Length > 6) {
                        uIps = new List<string>(2); uIps.Add(s);
                        AddMap(byIp, s, u);
                    }
                }
                object oDev;
                if (v.TryGetValue("dev", out oDev) && oDev != null) {
                    string s = oDev.ToString().ToUpperInvariant();
                    if (s.Length > 8) {
                        uDevs = new List<string>(2); uDevs.Add(s);
                        AddMap(byDev, s, u);
                    }
                }
                object oPrevIps;
                if (v.TryGetValue("prev_ips", out oPrevIps) && oPrevIps is IEnumerable) {
                    foreach (object pi in (IEnumerable)oPrevIps) {
                        if (pi == null) continue;
                        string s = pi.ToString();
                        if (s.Length > 6) {
                            if (uIps == null) uIps = new List<string>(2);
                            uIps.Add(s);
                            AddMap(byIp, s, u);
                        }
                    }
                }
                object oPrevDevs;
                if (v.TryGetValue("prev_devs", out oPrevDevs) && oPrevDevs is IEnumerable) {
                    foreach (object pd in (IEnumerable)oPrevDevs) {
                        if (pd == null) continue;
                        string s = pd.ToString().ToUpperInvariant();
                        if (s.Length > 8) {
                            if (uDevs == null) uDevs = new List<string>(2);
                            uDevs.Add(s);
                            AddMap(byDev, s, u);
                        }
                    }
                }
                if (uIps != null) ipsByUid[u] = uIps;
                if (uDevs != null) devsByUid[u] = uDevs;
            }
            _nickByUid = nickByUid;
            _prevNicksByUid = prevNicksByUid;
            _ipsByUid = ipsByUid;
            _devsByUid = devsByUid;
            _byIp = byIp;
            _byDev = byDev;
            _total = root.Count;
            _mtimeUtc = mt;
        } catch {}
        return _total;
    }

    public static string GetNick(string path, string uid) {
        if (string.IsNullOrEmpty(uid)) return "";
        EnsureLoaded(path, 300.0);
        string nm;
        if (_nickByUid.TryGetValue(uid, out nm) && !string.IsNullOrEmpty(nm)) return nm;
        return "";
    }

    public static string FindUidByName(string path, string query) {
        if (string.IsNullOrEmpty(query)) return "";
        EnsureLoaded(path, 300.0);
        if (_nickByUid.Count == 0) return "";
        string qRaw = query.Trim().ToLowerInvariant();
        string qRawNoSp = qRaw.Replace(" ", "");
        string qAsc = FoldAsciiName(query);
        string qAscNoSp = qAsc.Replace(" ", "");
        if (qRaw.Length < 2 && qAsc.Length < 2) return "";

        string bestU = "";
        int bestSc = 0;
        foreach (var kv in _nickByUid) {
            string u = kv.Key;
            string n = kv.Value;
            if (string.IsNullOrEmpty(n)) continue;
            string nRaw = n.Trim().ToLowerInvariant();
            string nRawNoSp = nRaw.Replace(" ", "");
            string nAsc = FoldAsciiName(n);
            string nAscNoSp = nAsc.Replace(" ", "");
            int sc = 0;
            if (nRaw == qRaw || (qRawNoSp.Length >= 2 && nRawNoSp == qRawNoSp)) sc = 600;
            else if (qAsc.Length >= 2 && (nAsc == qAsc || (qAscNoSp.Length >= 2 && nAscNoSp == qAscNoSp))) sc = 500;
            else if (qRawNoSp.Length >= 2 && (nRaw.StartsWith(qRaw) || nRawNoSp.StartsWith(qRawNoSp))) sc = 430 - Math.Min(60, Math.Abs(nRawNoSp.Length - qRawNoSp.Length));
            else if (qAscNoSp.Length >= 2 && (nAsc.StartsWith(qAsc) || nAscNoSp.StartsWith(qAscNoSp))) sc = 400 - Math.Min(60, Math.Abs(nAscNoSp.Length - qAscNoSp.Length));
            else if (qRawNoSp.Length >= 2 && (nRaw.Contains(qRaw) || nRawNoSp.Contains(qRawNoSp))) sc = 350 - Math.Min(60, Math.Abs(nRawNoSp.Length - qRawNoSp.Length));
            else if (qAscNoSp.Length >= 2 && (nAsc.Contains(qAsc) || nAscNoSp.Contains(qAscNoSp))) sc = 320 - Math.Min(60, Math.Abs(nAscNoSp.Length - qAscNoSp.Length));
            if (sc > bestSc) { bestSc = sc; bestU = u; if (sc >= 600) return bestU; }
        }
        if (bestSc >= 320) return bestU;
        foreach (var kv in _prevNicksByUid) {
            string u = kv.Key;
            foreach (string n in kv.Value) {
                if (string.IsNullOrEmpty(n)) continue;
                string nRaw = n.Trim().ToLowerInvariant();
                string nAsc = FoldAsciiName(n);
                int sc = 0;
                if (nRaw == qRaw) sc = 480;
                else if (qAsc.Length >= 2 && nAsc == qAsc) sc = 420;
                else if (qAscNoSp.Length >= 2 && nAsc.Contains(qAsc)) sc = 280;
                if (sc > bestSc) { bestSc = sc; bestU = u; }
            }
        }
        return bestU;
    }

    public static string[] FindMatches(string path, string uid, string ip, string dev, int maxOut, out int totalOut) {
        totalOut = EnsureLoaded(path, 300.0);
        if (totalOut <= 0 || string.IsNullOrEmpty(uid)) return new string[0];
        var myIps = new HashSet<string>();
        var myDevs = new HashSet<string>();
        if (!string.IsNullOrEmpty(ip) && ip.Length > 6) myIps.Add(ip);
        if (!string.IsNullOrEmpty(dev) && dev.Length > 8) myDevs.Add(dev.ToUpperInvariant());
        List<string> savedIps;
        if (_ipsByUid.TryGetValue(uid, out savedIps)) { foreach (var s in savedIps) myIps.Add(s); }
        List<string> savedDevs;
        if (_devsByUid.TryGetValue(uid, out savedDevs)) { foreach (var s in savedDevs) myDevs.Add(s); }

        var seen = new HashSet<string>();
        seen.Add(uid);
        var res = new List<string>(maxOut);
        foreach (var k in myIps) {
            List<string> others;
            if (_byIp.TryGetValue(k, out others)) {
                foreach (var o in others) {
                    if (seen.Add(o)) {
                        string nm;
                        if (!_nickByUid.TryGetValue(o, out nm) || string.IsNullOrEmpty(nm)) nm = o;
                        res.Add(o + "(" + nm + ")");
                        if (res.Count >= maxOut) return res.ToArray();
                    }
                }
            }
        }
        foreach (var k in myDevs) {
            List<string> others;
            if (_byDev.TryGetValue(k, out others)) {
                foreach (var o in others) {
                    if (seen.Add(o)) {
                        string nm;
                        if (!_nickByUid.TryGetValue(o, out nm) || string.IsNullOrEmpty(nm)) nm = o;
                        res.Add(o + "(" + nm + ")");
                        if (res.Count >= maxOut) return res.ToArray();
                    }
                }
            }
        }
        return res.ToArray();
    }
}
'@
}

function Get-AltsDbIndexed() {
    $tot = [MwAltsFastIndex]::EnsureLoaded($AltsDbPath, 300.0)
    return @{ total = $tot }
}

function Get-AltsMatches([string]$uid, [string]$ip, [string]$dev) {
    $uid = Normalize-MwUid $uid
    $matches = New-Object System.Collections.Generic.List[string]
    $total = 0
    try {
        $arr = [MwAltsFastIndex]::FindMatches($AltsDbPath, $uid, $ip, $dev, 4, [ref]$total)
        foreach ($x in $arr) { $matches.Add($x) }
    } catch {}
    return @{ list = $matches; total = $total }
}

function Convert-EpochLocal([object]$tsObj) {
    try {
        $ts = [int64]$tsObj
        if ($ts -le 100000) { return "—" }
        return [DateTimeOffset]::FromUnixTimeSeconds($ts).ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss")
    } catch { return "—" }
}

function Convert-LeIpv4([object]$ipObj) {
    try {
        $u = [uint32]([int64]$ipObj)
        if ($u -eq 0) { return "" }
        return "{0}.{1}.{2}.{3}" -f ($u -band 0xFF), (($u -shr 8) -band 0xFF), (($u -shr 16) -band 0xFF), (($u -shr 24) -band 0xFF)
    } catch { return "" }
}

$script:ProfileCache = @{}
function Get-MwProfileCard([string]$uid) {
    $uid = Normalize-MwUid $uid
    if (-not ($uid -match '^\d{5,}$')) { return $null }
    $now = [DateTime]::UtcNow
    if ($script:ProfileCache.ContainsKey($uid) -and ($now - $script:ProfileCache[$uid].ts).TotalSeconds -lt 60.0) {
        return $script:ProfileCache[$uid].data
    }

    # FAST PATH (~200-350ms): goi truc tiep cmd=query_uid qua socket TCP IPC dang mo, KHONG spawn mw_profile.exe!
    try {
        $reqLine = (@{ cmd = "query_uid"; uin = [int64]$uid } | ConvertTo-Json -Compress) + "`n"
        $ir = Invoke-IpcJsonLine $reqLine 4000
        if ($ir -and $ir.ok -and $ir.baseinfo) {
            $b = $ir.baseinfo
            $fi = $ir.friend_info
            $bp = $b.profile
            $fp = if ($fi) { $fi.profile } else { $null }
            $ex = $b.extra
            $nick = ""
            if ($b.RoleInfo -and $b.RoleInfo.NickName) { $nick = [string]$b.RoleInfo.NickName }
            elseif ($bp -and $bp.RoleInfo -and $bp.RoleInfo.NickName) { $nick = [string]$bp.RoleInfo.NickName }
            elseif ($fi -and $fi.baseinfo -and $fi.baseinfo.RoleInfo -and $fi.baseinfo.RoleInfo.NickName) { $nick = [string]$fi.baseinfo.RoleInfo.NickName }
            if (-not $nick) { $nick = $uid }

            $isOnl = ($fi -and $fi.online -eq $true)
            $status = if ($isOnl) { "Online" } else { "Offline" }
            $roomField = ""
            if ($ir.room -and $ir.room.room_id -and ([string]$ir.room.room_id) -ne "" -and ([string]$ir.room.room_id) -ne "0") {
                $lkTxt = if ($ir.room.room_password) { "Có khóa" } else { "Không khóa" }
                $roomField = "$($ir.room.room_id) ($lkTxt)"
                $status += " | Đang trong phòng: $roomField"
            }
            $country = ""
            if ($ex -and $ex.Country) { $country = [string]$ex.Country }
            elseif ($bp -and $bp.country) { $country = [string]$bp.country }
            elseif ($b.bind_country) { $country = [string]$b.bind_country }
            if (-not $country) { $country = "—" }

            $sexVal = if ($bp -and $null -ne $bp.sex) { [int]$bp.sex } elseif ($fp -and $null -ne $fp.sex) { [int]$fp.sex } else { 0 }
            $gender = switch ($sexVal) { 1 { "Nam" } 2 { "Nữ" } default { "—" } }

            $create = Convert-EpochLocal $b.CreateTime
            $lastIn = Convert-EpochLocal $b.LastLoginTime
            $ipStr  = Convert-LeIpv4 $b.LastLoginIP
            $devId  = if ($ex -and $ex.DeviceID) { [string]$ex.DeviceID } else { "" }

            $devSys = if ($ex -and $ex.DeviceSystem) { [string]$ex.DeviceSystem } else { "" }
            $devMod = if ($ex -and $ex.DeviceModel) { [string]$ex.DeviceModel } else { "" }
            $osShort = $devSys
            if ($devMod -and $devMod -ne "[]" -and $devMod -ne "{}") {
                if ($devMod.Trim().StartsWith("{")) {
                    try {
                        $dm = $devMod | ConvertFrom-Json
                        if ($dm.Model) { $osShort = "$($dm.Model) / $devSys" }
                    } catch {}
                } else {
                    $osShort = "$devMod / $devSys"
                }
            }
            if (-not $osShort) { $osShort = "—" }

            $coin = if ($null -ne $b.minicoin) { [string]$b.minicoin } else { "0" }
            $bean = if ($null -ne $b.minibean) { [string]$b.minibean } else { "0" }
            $coinTot = if ($null -ne $b.MiniCoinTotal) { [string]$b.MiniCoinTotal } else { "0" }
            $tree = if ($null -ne $b.level) { [string]$b.level } else { "0" }
            $devAcc = if ($b.isdeveloper -eq $true) { "Có" } else { "Không" }
            $frzAcc = if ($b.isfreeze -eq $true) { "Có" } else { "Không" }
            $rel = if ($fp -and $fp.relation) { $fp.relation } elseif ($bp -and $bp.relation) { $bp.relation } else { $null }
            $fr = if ($rel -and $null -ne $rel.friend_eachother) { [string]$rel.friend_eachother } else { "0" }
            $fans = if ($rel -and $null -ne $rel.friend_beattention) { [string]$rel.friend_beattention } else { "0" }
            $skinCnt = 0
            if ($bp -and $bp.RoleInfo -and $bp.RoleInfo.AvatarSkin) { $skinCnt = @($bp.RoleInfo.AvatarSkin).Count }
            elseif ($fp -and $fp.RoleInfo -and $fp.RoleInfo.AvatarSkin) { $skinCnt = @($fp.RoleInfo.AvatarSkin).Count }
            $moodRaw = if ($bp -and $bp.mood_text) { [string]$bp.mood_text } elseif ($fp -and $fp.mood_text) { [string]$fp.mood_text } else { "" }
            $mood = (($moodRaw -replace '#c[0-9A-Fa-f]{6}', '' -replace '#[A-Za-z]\d*', '') -replace '\s+', ' ').Trim()
            if ($mood.Length -gt 75) { $mood = $mood.Substring(0, 75) + "..." }

            $altRes = Get-AltsMatches $uid $ipStr $devId
            $data = @{
                uid = $uid; nick = $nick; status = $status; online = [bool]$isOnl; room = $roomField; country = $country; gender = $gender;
                create = $create; lastIn = $lastIn; osShort = $osShort; coin = $coin; bean = $bean;
                coinTot = $coinTot; tree = $tree; devAcc = $devAcc; freezeAcc = $frzAcc; dl = "—";
                fr = $fr; fans = $fans; skin = [string]$skinCnt; mood = $mood;
                altList = $altRes.list; altTotal = $altRes.total
            }
            if ($script:ProfileCache.Count -gt 64) { $script:ProfileCache.Clear() }
            $script:ProfileCache[$uid] = @{ ts = $now; data = $data }
            return $data
        }
    } catch {}

    # FALLBACK: chi goi mw_profile.exe --card neu IPC truc tiep khong tra baseinfo
    if (-not (Test-Path $MwProfileExe)) { return $null }
    try {
        $cardLines = & $MwProfileExe --card $uid 2>$null
        $kv = @{}
        foreach ($cl in $cardLines) {
            $s = ([string]$cl).Trim()
            if (-not $s) { continue }
            # Giu nguyen dong Trang thai (co dang "Trang thai: Online | Dang trong phong: ...")
            if ($s -match '^Tr.*ng th.*:') {
                $idx = $s.IndexOf(":")
                if ($idx -gt 0) {
                    $kv[$s.Substring(0, $idx).Trim()] = $s.Substring($idx + 1).Trim()
                }
                continue
            }
            $segs = if ($s.Contains("|") -and $s -notmatch '^T.*m tr.*:') { $s -split '\|' } else { @($s) }
            foreach ($seg in $segs) {
                $segT = ([string]$seg).Trim()
                $idx = $segT.IndexOf(":")
                if ($idx -gt 0) {
                    $k = $segT.Substring(0, $idx).Trim()
                    $v = $segT.Substring($idx + 1).Trim()
                    if ($k) { $kv[$k] = $v }
                }
            }
        }
        if ($kv.Count -eq 0) { return $null }
        $pick = { param($pat) foreach ($k in $kv.Keys) { if ($k -match $pat) { return $kv[$k] } }; return "" }
        $stripEm = { param($s) ([string]$s -replace '[\u2600-\u27BF\uD83C-\uDBFF\uDC00-\uDFFF]', '' -replace '\s+', ' ').Trim() }
        $nick    = & $pick '^Nickname$'
        if (-not $nick) { $nick = $uid }
        $status  = & $stripEm (& $pick 'Tr.*ng th')
        $country = & $stripEm (& $pick 'Qu.*c gia')
        $gender  = & $stripEm (& $pick 'Gi.*i t')
        $create  = & $pick 'Ng.*y t'
        $lastIn  = & $pick '^..ng nh.*p cu'
        $ipStr   = & $pick '^IP '
        $devId   = & $pick '^Device ID$'
        $osRaw   = & $pick 'H.*u h.*nh'
        $osShort = ($osRaw -replace '\s*\(Model:\s*\[\s*\]\)', '').Trim()
        if ($osRaw -match '^([^\(]+)\(Model:\s*(\{.*\})\)') {
            $osName = $Matches[1].Trim()
            try {
                $dm = $Matches[2] | ConvertFrom-Json
                if ($dm.Model) { $osShort = "$($dm.Model) / $osName" }
            } catch {}
        }
        $coin    = & $pick '^Mini Coin$'
        $bean    = & $pick '^Mini Bean$'
        $coinTot = & $pick 'T.*ng n.*p'
        $tree    = & $pick 'C.*p c.*y'
        $devAcc  = & $pick '^Developer$'
        $frzAcc  = & $pick 'Kh.*a acc'
        $dl      = & $pick 'l.*t t.*i'
        $fr      = & $pick '^B.*n b'
        $fans    = & $pick 'theo d.*i'
        $skin    = & $pick 'skin avatar'
        $mood    = (& $pick '^T.*m tr') -replace '#c[0-9A-Fa-f]{6}', '' -replace '#[A-Za-z]\d*', ''
        $mood    = ($mood -replace '\s+', ' ').Trim()
        if ($mood.Length -gt 160) { $mood = $mood.Substring(0, 160) + "..." }
        $altRes  = Get-AltsMatches $uid $ipStr $devId
        $isOnlCard = ($status -match '(?i)\bOnline\b')
        $roomCard = ""
        if ($status -match '(?i)trong ph[^:]*:\s*(.+)$') { $roomCard = $Matches[1].Trim() }
        $data = @{
            uid = $uid; nick = $nick; status = $status; online = $isOnlCard; room = $roomCard; country = $country; gender = $gender;
            create = $create; lastIn = $lastIn; osShort = $osShort; coin = $coin; bean = $bean;
            coinTot = $coinTot; tree = $tree; devAcc = $devAcc; freezeAcc = $frzAcc; dl = $dl;
            fr = $fr; fans = $fans; skin = $skin; mood = $mood;
            altList = $altRes.list; altTotal = $altRes.total
        }
        if ($script:ProfileCache.Count -gt 64) { $script:ProfileCache.Clear() }
        $script:ProfileCache[$uid] = @{ ts = $now; data = $data }
        return $data
    } catch { return $null }
}

function Invoke-MwProfileCheck([string]$uid) {
    $d = Get-MwProfileCard $uid
    if (-not $d) { return @("Khong tra duoc UID $uid.") }
    $altStr = if ($d.altList.Count -gt 0) { ($d.altList -join ", ") } else { "Khong co" }
    $l1 = "[Ho so] $($d.nick) ($($d.uid)) | $($d.status) | $($d.country) | $($d.gender)"
    $l2 = "[Dang nhap] Tao: $($d.create) | Cuoi: $($d.lastIn) | Thiet bi: $($d.osShort)"
    $l3 = "[Thong so] Coin: $($d.coin) | Bean: $($d.bean) | Tong nap: $($d.coinTot) | Cay: $($d.tree) | Dev: $($d.devAcc) | Khoa acc: $($d.freezeAcc) | Ban be: $($d.fr) | Theo doi: $($d.fans) | Skin: $($d.skin)"
    $l4 = "[Acc trung ($($d.altTotal))] $altStr" + $(if ($d.mood) { " | Tam trang: $($d.mood)" } else { "" })
    return @($l1, $l2, $l3, $l4)
}

# === SOCIAL OSINT ENGINE v2 (Instagram SSR + Discord Full API + TikTok 3-Tier + Cross-Platform DB) ===
$script:SocialDbPath = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_social_db.json" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_social_db.json" }
$script:SocialDb = @{ links = @{}; snapshots = @{} }
$script:SocialDbDirty = $false
$script:SocialDbLastSave = [DateTime]::UtcNow

function Safe-TruncateUtf16([string]$s, [int]$maxLen) {
    if (-not $s -or $s.Length -le $maxLen) { return $s }
    $cut = [Math]::Max(1, $maxLen - 3)
    if ($cut -gt 0 -and [char]::IsHighSurrogate($s[$cut - 1])) { $cut-- }
    return $s.Substring(0, $cut) + "..."
}

function Format-CompactCount([int64]$n) {
    if ($n -ge 1000000000) { return ([string]::Format([Globalization.CultureInfo]::InvariantCulture, "{0:0.#}B", ($n / 1000000000.0))) }
    if ($n -ge 1000000)    { return ([string]::Format([Globalization.CultureInfo]::InvariantCulture, "{0:0.#}M", ($n / 1000000.0))) }
    if ($n -ge 1000)       { return ([string]::Format([Globalization.CultureInfo]::InvariantCulture, "{0:0.#}K", ($n / 1000.0))) }
    return [string]$n
}

function Format-ExactInt([int64]$n) {
    return $n.ToString("#,0", [Globalization.CultureInfo]::InvariantCulture)
}

function ConvertFrom-IgMediaPkDate([string]$pkStr) {
    if ($pkStr -notmatch '^\d{15,20}$') { return "" }
    try {
        [int64]$pk = [int64]$pkStr
        [int64]$ms = ($pk -shr 23) + 1314220021721
        $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        if ($ms -ge 1314220021721 -and $ms -le ($nowMs + 86400000)) {
            return ([DateTimeOffset]::FromUnixTimeMilliseconds($ms).UtcDateTime.AddHours(7).ToString("dd/MM/yyyy HH:mm"))
        }
    } catch {}
    return ""
}

function ConvertFrom-TikTokSnowflakeDate([string]$idStr, [bool]$withTime = $false) {
    if ($idStr -notmatch '^\d{15,20}$') { return "" }
    try {
        [int64]$raw = [int64]$idStr
        [int64]$sec = $raw -shr 32
        $nowSec = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        if ($sec -ge 1388534400 -and $sec -le ($nowSec + 86400)) {
            $fmt = if ($withTime) { "dd/MM/yyyy HH:mm" } else { "dd/MM/yyyy" }
            return ([DateTimeOffset]::FromUnixTimeSeconds($sec).UtcDateTime.AddHours(7).ToString($fmt))
        }
    } catch {}
    return ""
}

function Load-SocialDb {
    $script:SocialDb = @{ links = @{}; snapshots = @{} }
    if (-not (Test-Path $script:SocialDbPath)) { return }
    try {
        $raw = [IO.File]::ReadAllText($script:SocialDbPath, [Text.Encoding]::UTF8)
        if (-not $raw -or -not $raw.Trim()) { return }
        $j = $raw | ConvertFrom-Json
        if ($j.links) {
            foreach ($p in $j.links.PSObject.Properties) {
                $v = $p.Value
                $script:SocialDb.links[[string]$p.Name] = @{
                    nick = [string]$v.nick; ig = [string]$v.ig; dis = [string]$v.dis; tt = [string]$v.tt; ts = [string]$v.ts
                }
            }
        }
        if ($j.snapshots) {
            foreach ($p in $j.snapshots.PSObject.Properties) {
                $v = $p.Value
                $script:SocialDb.snapshots[[string]$p.Name] = @{
                    fl = [int64]$v.fl; nick = [string]$v.nick; priv = [string]$v.priv; id = [string]$v.id; ts = [string]$v.ts
                }
            }
        }
    } catch {}
}

function Save-SocialDb([bool]$force = $false) {
    if (-not $script:SocialDbDirty -and (-not $force)) { return }
    if ((-not $force) -and ([DateTime]::UtcNow - $script:SocialDbLastSave).TotalSeconds -lt 15.0) { return }
    try {
        if ($script:SocialDb.snapshots.Count -gt 400) {
            $drop = @($script:SocialDb.snapshots.GetEnumerator() | Sort-Object { $_.Value.ts } | Select-Object -First 80 | ForEach-Object { $_.Key })
            foreach ($dk in $drop) { $script:SocialDb.snapshots.Remove($dk) }
        }
        $payload = [ordered]@{ links = $script:SocialDb.links; snapshots = $script:SocialDb.snapshots }
        $json = ($payload | ConvertTo-Json -Depth 6)
        $tmp = $script:SocialDbPath + ".tmp"
        [IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -Path $tmp -Destination $script:SocialDbPath -Force
        $script:SocialDbDirty = $false
        $script:SocialDbLastSave = [DateTime]::UtcNow
    } catch {}
}

function Update-SocialSnapshot([string]$key, [int64]$fl, [string]$nick, [string]$priv, [string]$id = "") {
    if (-not $key) { return "" }
    $k = $key.ToLower()
    $diffParts = New-Object System.Collections.Generic.List[string]
    if ($script:SocialDb.snapshots.ContainsKey($k)) {
        $prev = $script:SocialDb.snapshots[$k]
        if ($fl -ge 0 -and $prev.fl -ge 0 -and $fl -ne $prev.fl) {
            $d = $fl - $prev.fl
            $sign = if ($d -gt 0) { "+$d" } else { "$d" }
            $diffParts.Add("$sign FL")
        }
        if ($nick -and $prev.nick -and ($nick -ine $prev.nick)) {
            $diffParts.Add("đổi tên từ '$($prev.nick)'")
        }
        if ($priv -and $prev.priv -and ($priv -ine $prev.priv)) {
            $diffParts.Add("$($prev.priv)->$priv")
        }
    }
    $script:SocialDb.snapshots[$k] = @{
        fl = $fl; nick = $nick; priv = $priv; id = $id; ts = (Get-Date -Format 'yyyy-MM-dd HH:mm')
    }
    $script:SocialDbDirty = $true
    Save-SocialDb $false
    if ($diffParts.Count -gt 0) { return ("Biến động: " + ($diffParts -join ", ")) }
    return ""
}

function Extract-SocialHandlesFromMood([string]$mood) {
    $res = @{ ig = ""; dis = ""; tt = "" }
    if (-not $mood) { return $res }
    if ($mood -match '(?i)(?:^|[\s|,;/])(?:ig|ins|insta(?:gram)?)\s*[:=\-@]?\s*([A-Za-z0-9._]{2,30})') {
        $res.ig = $Matches[1].TrimEnd('.', ',', ';')
    }
    if ($mood -match '(?i)(?:^|[\s|,;/])(?:dis(?:cord)?|dc)\s*[:=\-@]?\s*([A-Za-z0-9._#]{2,32})') {
        $res.dis = $Matches[1].TrimEnd('.', ',', ';')
    }
    if ($mood -match '(?i)(?:^|[\s|,;/])(?:tik(?:tok)?|ttok|tt)\s*[:=\-@]?\s*([A-Za-z0-9._]{2,24})') {
        $cand = $Matches[1].TrimEnd('.', ',', ';')
        if ($cand -notmatch '^\d{5,10}$') { $res.tt = $cand }
    }
    return $res
}

function Record-PlayerSocialLinks([string]$uid, [string]$nick, [string]$mood) {
    $u = Normalize-MwUid $uid
    if (-not $u) { return }
    $h = Extract-SocialHandlesFromMood $mood
    if (-not $h.ig -and -not $h.dis -and -not $h.tt) { return }
    $cur = if ($script:SocialDb.links.ContainsKey($u)) { $script:SocialDb.links[$u] } else { @{ nick = ""; ig = ""; dis = ""; tt = ""; ts = "" } }
    if ($nick) { $cur.nick = $nick }
    if ($h.ig) { $cur.ig = $h.ig }
    if ($h.dis) { $cur.dis = $h.dis }
    if ($h.tt) { $cur.tt = $h.tt }
    $cur.ts = (Get-Date -Format 'yyyy-MM-dd HH:mm')
    $script:SocialDb.links[$u] = $cur
    $script:SocialDbDirty = $true
    Save-SocialDb $false
}

Load-SocialDb

$script:IgProfileCache = @{}

function Get-InstagramProfile([string]$rawHandle) {
    $raw = ([string]$rawHandle).Trim().Trim('"', "'", ',', '!', ';')
    if (-not $raw) { return @("Thiếu username hoặc link Instagram cần tra (VD: /AI tra ig jollibee).") }

    # 1. Ho tro link bai viet / Reel Instagram (tranh nhan nham 'p'/'reel' thanh username)
    if ($raw -match '(?i)instagram\.com/(?:p|reel|reels|tv)/([A-Za-z0-9_-]{5,30})') {
        $sc = $Matches[1]
        try {
            $reqP = [Net.HttpWebRequest]::Create("https://www.instagram.com/p/$sc/")
            $reqP.Method = "GET"
            $reqP.UserAgent = "facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)"
            $reqP.Accept = "text/html,application/xhtml+xml"
            $reqP.Headers.Add("Accept-Language", "en-US,en;q=0.9")
            $reqP.AutomaticDecompression = [Net.DecompressionMethods]::GZip -bor [Net.DecompressionMethods]::Deflate
            $reqP.KeepAlive = $false; $reqP.Timeout = 7500; $reqP.ReadWriteTimeout = 7500
            $respP = $reqP.GetResponse()
            $htmlP = ""
            try { $srP = New-Object IO.StreamReader($respP.GetResponseStream(), [Text.Encoding]::UTF8); try { $htmlP = $srP.ReadToEnd() } finally { $srP.Close() } } finally { $respP.Close() }
            $metaP = ""
            if ($htmlP -match '<meta[^>]+(?:name="description"[^>]+content="([^"]*)"|content="([^"]*)"[^>]+name="description")') {
                $metaP = [Net.WebUtility]::HtmlDecode($(if ($Matches[1]) { $Matches[1] } else { $Matches[2] }))
            } elseif ($htmlP -match '<meta[^>]+(?:property="og:description"[^>]+content="([^"]*)"|content="([^"]*)"[^>]+property="og:description")') {
                $metaP = [Net.WebUtility]::HtmlDecode($(if ($Matches[1]) { $Matches[1] } else { $Matches[2] }))
            }
            $metaP = ($metaP -replace '[\r\n]+', ' ' -replace '\s+', ' ').Trim()
            if ($metaP) { return @((Safe-TruncateUtf16 "[IG Post/$sc] $metaP" 188)) }
            return @("Không đọc được bài viết Instagram '$sc' (có thể riêng tư hoặc đã xóa).")
        } catch {
            $scCode = Get-HttpStatus $_.Exception
            return @("Không tra được bài viết Instagram '$sc' lúc này (HTTP $scCode).")
        }
    }

    $h = $raw
    if ($h -match '(?i)instagram\.com/([A-Za-z0-9._]{1,30})') { $h = $Matches[1] }
    $h = $h.TrimStart('@').TrimEnd('/', '?', '.', ',', '!', ';', ':')
    if ($h -notmatch '^[A-Za-z0-9._]{1,30}$' -or $h.ToLower() -in @('p','reel','reels','tv','stories','explore','accounts','direct')) {
        return @("Tên tài khoản Instagram '$rawHandle' không hợp lệ (chỉ gồm chữ, số, dấu chấm, gạch dưới).")
    }
    $hKey = $h.ToLower()
    if ($script:IgProfileCache.ContainsKey($hKey)) {
        $ce = $script:IgProfileCache[$hKey]
        if (([DateTime]::UtcNow - $ce.ts).TotalMinutes -lt 5) { return $ce.val }
    }

    try {
        $url = "https://www.instagram.com/$h/"
        $req = [Net.HttpWebRequest]::Create($url)
        $req.Method = "GET"
        $req.UserAgent = "facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)"
        $req.Accept = "text/html,application/xhtml+xml"
        $req.Headers.Add("Accept-Language", "en-US,en;q=0.9")
        $req.AutomaticDecompression = [Net.DecompressionMethods]::GZip -bor [Net.DecompressionMethods]::Deflate
        $req.KeepAlive = $false
        $req.Timeout = 8000
        $req.ReadWriteTimeout = 8000
        $resp = $req.GetResponse()
        $html = ""
        try {
            $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
            try { $html = $sr.ReadToEnd() } finally { $sr.Close() }
        } finally {
            $resp.Close()
        }
        $decHtml = {
            param([string]$s)
            if (-not $s) { return "" }
            $s = [Net.WebUtility]::HtmlDecode($s)
            $s = [regex]::Replace($s, '&#x([0-9a-fA-F]+);', { param($m) try { [char]::ConvertFromUtf32([Convert]::ToInt32($m.Groups[1].Value, 16)) } catch { $m.Value } })
            $s = [regex]::Replace($s, '&#(\d+);', { param($m) try { [char]::ConvertFromUtf32([int]$m.Groups[1].Value) } catch { $m.Value } })
            return $s
        }

        # 2. Parse khoi JSON sach xig_user_by_igid_v2 tu SSR Relay (khong dinh DuplicateKeysInJsonString)
        $uObj = $null
        if ($html -match '"xig_user_by_igid_v2":(\{"full_name":.*?"is_private":(?:true|false)\})') {
            try { $uObj = $Matches[1] | ConvertFrom-Json } catch {}
        }

        $ogTitle = ""
        if ($html -match '<meta[^>]+(?:property="og:title"[^>]+content="([^"]*)"|content="([^"]*)"[^>]+property="og:title")') {
            $ogTitle = (& $decHtml $(if ($Matches[1]) { $Matches[1] } else { $Matches[2] }))
        }
        $ogDesc = ""
        if ($html -match '<meta[^>]+(?:property="og:description"[^>]+content="([^"]*)"|content="([^"]*)"[^>]+property="og:description")') {
            $ogDesc = (& $decHtml $(if ($Matches[1]) { $Matches[1] } else { $Matches[2] }))
        }
        $metaDesc = ""
        if ($html -match '<meta[^>]+(?:content="([^"]*)"[^>]+name="description"|name="description"[^>]+content="([^"]*)")') {
            $metaDesc = (& $decHtml $(if ($Matches[1]) { $Matches[1] } else { $Matches[2] }))
        }
        $igId = ""
        if ($uObj -and $uObj.pk) { $igId = [string]$uObj.pk }
        elseif ($html -match '"profile_id":"(\d+)"') { $igId = $Matches[1] }
        elseif ($html -match '"pk":"(\d+)"') { $igId = $Matches[1] }

        if ((-not $uObj) -and (-not $ogTitle) -and (-not $igId)) {
            return @("Không tìm thấy tài khoản Instagram @$h.")
        }

        $uname = if ($uObj -and $uObj.username) { [string]$uObj.username } else { $h }
        $dispName = ""
        if ($uObj -and $uObj.full_name) {
            $dispName = ([string]$uObj.full_name -replace '[\r\n]+', ' ' -replace '\s+', ' ').Trim()
        } elseif ($ogTitle -match '^(.*?)\s*\(@[A-Za-z0-9._]+\)') {
            $dispName = $Matches[1].Trim()
        }

        $srcDesc = if ($metaDesc) { $metaDesc } else { $ogDesc }
        $postsCnt = ""; $metaFl = ""; $metaFlng = ""
        if ($srcDesc -match '([0-9.,]+[KMBkmb]?)\s+Followers,\s*([0-9.,]+[KMBkmb]?)\s+Following,\s*([0-9.,]+[KMBkmb]?)\s+Posts') {
            $metaFl = $Matches[1]; $metaFlng = $Matches[2]; $postsCnt = $Matches[3]
        }

        [int64]$flNum = -1
        $flStr = $metaFl; $flngStr = $metaFlng
        if ($uObj -and $null -ne $uObj.follower_count) {
            $flNum = [int64]$uObj.follower_count
            $flStr = Format-ExactInt $flNum
        }
        if ($uObj -and $null -ne $uObj.following_count) {
            $flngStr = Format-ExactInt ([int64]$uObj.following_count)
        }

        $bio = ""
        if ($uObj -and $uObj.biography) {
            $bio = [string]$uObj.biography
        } elseif ($html -match '"biography":"((?:\\.|[^"\\])*)"' -and $Matches[1]) {
            try { $bio = [string](('"' + $Matches[1] + '"') | ConvertFrom-Json) } catch { $bio = $Matches[1] }
        } elseif ($metaDesc -match 'on Instagram:\s*"(.+)"\s*$') {
            $bio = $Matches[1]
        }
        $bio = ($bio -replace '[\r\n]+', ' ' -replace '\s+', ' ').Trim()

        $privStr = ""
        if ($uObj -and $null -ne $uObj.is_private) {
            $privStr = if ($uObj.is_private -eq $true) { "Riêng tư" } else { "Công khai" }
        } elseif ($html -match '"is_private":(true|false)') {
            $privStr = if ($Matches[1] -eq "true") { "Riêng tư" } else { "Công khai" }
        }
        $verStr = ""
        if (($uObj -and $uObj.is_verified -eq $true) -or ($html -match '"is_verified":true')) { $verStr = "Tích xanh" }

        $storyStr = ""
        if ($uObj -and $uObj.latest_reel_media -and ([int64]$uObj.latest_reel_media -gt 0)) {
            try {
                $stDt = [DateTimeOffset]::FromUnixTimeSeconds([int64]$uObj.latest_reel_media).UtcDateTime.AddHours(7).ToString("HH:mm dd/MM")
                $storyStr = "Story đang có ($stDt)"
            } catch {}
        }
        $reelsStr = if ($uObj -and $uObj.has_any_clips -eq $true) { "Có Reels" } else { "" }
        $pronStr = if ($uObj -and $uObj.pronouns -and $uObj.pronouns.Count -gt 0) { ($uObj.pronouns -join "/") } else { "" }
        $gateStr = if ($uObj -and $uObj.gating_ruling) { "Hạn chế độ tuổi" } else { "" }

        # 3. Trich bai dang moi nhat tu polaris_timeline_connection (0 request them)
        $latestPostStr = ""
        $tlIdx = $html.IndexOf('"polaris_timeline_connection":')
        if ($tlIdx -ge 0) {
            $tlSlice = $html.Substring($tlIdx, [Math]::Min(80000, $html.Length - $tlIdx))
            $pms = [regex]::Matches($tlSlice, '"__typename":"(XIGPolaris\w+)"[^\}]{0,240}"is_timeline_pinned":(true|false),"pk":"(\d{15,20})"')
            [int64]$newestPk = 0; $newestType = ""; $pinnedCnt = 0
            foreach ($pm in $pms) {
                if ($pm.Groups[2].Value -eq "true") { $pinnedCnt++ }
                [int64]$pVal = [int64]$pm.Groups[3].Value
                if ($pVal -gt $newestPk) { $newestPk = $pVal; $newestType = $pm.Groups[1].Value }
            }
            if ($newestPk -gt 0) {
                $pDate = ConvertFrom-IgMediaPkDate ([string]$newestPk)
                $pKind = if ($newestType -match 'Video') { "Reel/Video" } elseif ($newestType -match 'Carousel') { "Album" } else { "Ảnh" }
                $pinTxt = if ($pinnedCnt -gt 0) { ", $pinnedCnt ghim" } else { "" }
                if ($pDate) { $latestPostStr = "Bài mới: $pDate ($pKind$pinTxt)" }
            }
        }

        # 4. Tuy chon: neu chu phong cai IG_SESSIONID thi goi them web_profile_info lay external_url/category
        $extUrl = ""; $catName = ""
        $igSess = (Get-CfgVar "IG_SESSIONID" "").Trim()
        if ($igSess) {
            try {
                $reqA = [Net.HttpWebRequest]::Create("https://www.instagram.com/api/v1/users/web_profile_info/?username=$uname")
                $reqA.Method = "GET"
                $reqA.UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
                $reqA.Headers.Add("x-ig-app-id", "936619743392459")
                $reqA.Headers.Add("Cookie", "sessionid=$igSess")
                $reqA.AutomaticDecompression = [Net.DecompressionMethods]::GZip -bor [Net.DecompressionMethods]::Deflate
                $reqA.Timeout = 4500; $reqA.ReadWriteTimeout = 4500; $reqA.KeepAlive = $false
                $respA = $reqA.GetResponse()
                try {
                    $srA = New-Object IO.StreamReader($respA.GetResponseStream(), [Text.Encoding]::UTF8)
                    try { $ja = ($srA.ReadToEnd() | ConvertFrom-Json) } finally { $srA.Close() }
                    if ($ja -and $ja.data -and $ja.data.user) {
                        if ($ja.data.user.category_name) { $catName = [string]$ja.data.user.category_name }
                        if ($ja.data.user.external_url)  { $extUrl = [string]$ja.data.user.external_url }
                    }
                } finally { $respA.Close() }
            } catch {}
        }

        $diffTag = Update-SocialSnapshot "ig:$hKey" $flNum $dispName $privStr $igId

        $p1 = New-Object System.Collections.Generic.List[string]
        $hdr = if ($dispName -and ($dispName -ine $uname)) { "[IG] @$uname ($dispName)" } else { "[IG] @$uname" }
        $p1.Add($hdr)
        $stSegs = New-Object System.Collections.Generic.List[string]
        if ($flStr)    { $stSegs.Add("$flStr FL") }
        if ($flngStr)  { $stSegs.Add("$flngStr Đang FL") }
        if ($postsCnt) { $stSegs.Add("$postsCnt bài") }
        if ($stSegs.Count -gt 0) { $p1.Add(($stSegs -join ", ")) }
        if ($privStr) { $p1.Add($privStr) }
        if ($verStr)  { $p1.Add($verStr) }
        if ($igId)    { $p1.Add("ID: $igId") }

        $p2 = New-Object System.Collections.Generic.List[string]
        if ($storyStr)      { $p2.Add($storyStr) }
        if ($reelsStr)      { $p2.Add($reelsStr) }
        if ($latestPostStr) { $p2.Add($latestPostStr) }
        if ($catName)       { $p2.Add("Nhóm: $catName") }
        if ($pronStr)       { $p2.Add("Xưng hô: $pronStr") }
        if ($gateStr)       { $p2.Add($gateStr) }
        if ($extUrl)        { $p2.Add("Link: " + (Safe-TruncateUtf16 $extUrl 45)) }
        if ($diffTag)       { $p2.Add($diffTag) }
        if ($bio)           { $p2.Add("Bio: " + (Safe-TruncateUtf16 $bio 82)) }

        $outLines = New-Object System.Collections.Generic.List[string]
        $outLines.Add((Safe-TruncateUtf16 ($p1 -join " | ") 188))
        if ($p2.Count -gt 0) {
            $outLines.Add((Safe-TruncateUtf16 ("[IG+] " + ($p2 -join " | ")) 188))
        }
        $arrOut = @($outLines)
        if ($script:IgProfileCache.Count -gt 120) { $script:IgProfileCache.Clear() }
        $script:IgProfileCache[$hKey] = @{ ts = [DateTime]::UtcNow; val = $arrOut }
        return $arrOut
    } catch {
        $code = Get-HttpStatus $_.Exception
        if ($code -eq 404) { return @("Không tìm thấy tài khoản Instagram @$h.") }
        return @("Không tra được Instagram @$h lúc này (HTTP $code).")
    }
}

$script:DiscordBotToken = $null
$script:DiscordGuildCache = $null
$script:DiscordGuildCacheTs = [DateTime]::MinValue
$script:DiscordGuildRolesCache = @{}
$script:DiscordHandleCache = @{}
$script:DiscordUserCache = @{}
$script:DiscordInviteCache = @{}
$script:DiscordRateBlockedUntil = [DateTime]::MinValue

function Get-DiscordBotToken {
    if ($script:DiscordBotToken) { return $script:DiscordBotToken }
    $t = ""
    foreach ($cand in @((Join-Path $script:BridgeDir "token.txt"), "C:\Users\PC\Desktop\mw_bot_cpp\token.txt")) {
        if ($cand -and (Test-Path $cand)) {
            try { $t = ([IO.File]::ReadAllText($cand, [Text.Encoding]::UTF8)).Trim() } catch {}
            if ($t) { break }
        }
    }
    if (-not $t) { $t = (Get-CfgVar "DISCORD_TOKEN" "").Trim() }
    if ($t) { $script:DiscordBotToken = $t }
    return $t
}

function Get-MwSignedVoiceUin([string]$channelId, [string]$roleTag = "ai_relay", [int]$salt = 0) {
    try {
        $tok = Get-DiscordBotToken
        if ($tok -and $channelId) {
            $payload = "mw_guard_v1|$tok|$channelId|$roleTag|$salt"
            $md5 = [System.Security.Cryptography.MD5]::Create()
            try {
                $hash = $md5.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($payload))
            } finally {
                $md5.Dispose()
            }
            $hex = [BitConverter]::ToString($hash).Replace("-", "").ToLowerInvariant()
            $val = [Convert]::ToUInt64($hex.Substring(0, 12), 16)
            return [string]([int64]1338100000 + [int64]($val % [uint64]900000))
        }
    } catch {}
    return [string](Get-Random -Minimum 1338869500 -Maximum 1338869980)
}

function ConvertFrom-DiscordSnowflake([string]$idStr) {
    try {
        [int64]$sf = [int64]$idStr
        [int64]$ms = ($sf -shr 22) + 1420070400000
        $dtUtc = [DateTimeOffset]::FromUnixTimeMilliseconds($ms).UtcDateTime
        return $dtUtc.AddHours(7).ToString("dd/MM/yyyy HH:mm")
    } catch { return "" }
}

function Format-DiscordBadges([int]$flags) {
    $b = New-Object System.Collections.Generic.List[string]
    if ($flags -band (1 -shl 0))  { $b.Add("Staff") }
    if ($flags -band (1 -shl 1))  { $b.Add("Partner") }
    if ($flags -band (1 -shl 2))  { $b.Add("HypeSquad Events") }
    if ($flags -band (1 -shl 3))  { $b.Add("Bug Hunter 1") }
    if ($flags -band (1 -shl 6))  { $b.Add("Bravery") }
    if ($flags -band (1 -shl 7))  { $b.Add("Brilliance") }
    if ($flags -band (1 -shl 8))  { $b.Add("Balance") }
    if ($flags -band (1 -shl 9))  { $b.Add("Early Supporter") }
    if ($flags -band (1 -shl 10)) { $b.Add("Team User") }
    if ($flags -band (1 -shl 14)) { $b.Add("Bug Hunter 2") }
    if ($flags -band (1 -shl 16)) { $b.Add("Verified Bot") }
    if ($flags -band (1 -shl 17)) { $b.Add("Early Dev") }
    if ($flags -band (1 -shl 18)) { $b.Add("Certified Mod") }
    if ($flags -band (1 -shl 19)) { $b.Add("HTTP Bot") }
    if ($flags -band (1 -shl 20)) { $b.Add("SPAMMER") }
    if ($flags -band (1 -shl 22)) { $b.Add("Active Dev") }
    return ($b -join ", ")
}

function Get-DiscordCosmeticSignals($u) {
    $s = New-Object System.Collections.Generic.List[string]
    if ($u.avatar) {
        if (([string]$u.avatar).StartsWith("a_")) { $s.Add("Nitro: Avt động") }
    } else {
        $s.Add("Avt mặc định")
    }
    if ($u.banner) {
        if (([string]$u.banner).StartsWith("a_")) { $s.Add("Banner động") } else { $s.Add("Có Banner") }
    }
    if ($u.avatar_decoration_data -and $u.avatar_decoration_data.sku_id) { $s.Add("Khung Avt") }
    if ($u.collectibles -and $u.collectibles.nameplate) {
        $npLbl = ""
        if ($u.collectibles.nameplate.asset -and ([string]$u.collectibles.nameplate.asset) -match 'nameplates/([^/]+)/') {
            $npLbl = " ($($Matches[1]))"
        }
        $s.Add("Nameplate$npLbl")
    }
    if ($u.banner_color) { $s.Add("Màu $($u.banner_color)") }
    return ($s -join ", ")
}

function Invoke-DiscordApiGet([string]$apiPath, [bool]$useBot = $true, [int]$timeoutMs = 7000) {
    if ([DateTime]::UtcNow -lt $script:DiscordRateBlockedUntil) {
        Start-Sleep -Milliseconds 600
    }
    $url = "https://discord.com/api/v10$apiPath"
    $req = [Net.HttpWebRequest]::Create($url)
    $req.Method = "GET"
    $req.UserAgent = "DiscordBot (mw_ai_bridge, 2.0)"
    $req.Accept = "application/json"
    if ($useBot) {
        $tok = Get-DiscordBotToken
        if ($tok) { $req.Headers.Add("Authorization", "Bot $tok") }
    }
    $req.AutomaticDecompression = [Net.DecompressionMethods]::GZip -bor [Net.DecompressionMethods]::Deflate
    $req.KeepAlive = $false
    $req.Timeout = $timeoutMs
    $req.ReadWriteTimeout = $timeoutMs
    try {
        $resp = $req.GetResponse()
        try {
            $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
            try { return ($sr.ReadToEnd() | ConvertFrom-Json) } finally { $sr.Close() }
        } finally {
            $resp.Close()
        }
    } catch {
        $sc = Get-HttpStatus $_.Exception
        if ($sc -eq 429) {
            $script:DiscordRateBlockedUntil = [DateTime]::UtcNow.AddSeconds(2)
        }
        throw
    }
}

function Get-DiscordGuildRolesMap([string]$gid) {
    if (-not $gid) { return @{} }
    if ($script:DiscordGuildRolesCache.ContainsKey($gid)) {
        $ce = $script:DiscordGuildRolesCache[$gid]
        if (([DateTime]::UtcNow - $ce.ts).TotalMinutes -lt 10) { return $ce.map }
    }
    $map = @{}
    try {
        $roles = Invoke-DiscordApiGet "/guilds/$gid/roles" $true 5000
        foreach ($r in @($roles)) {
            if ($r -and $r.id -and $r.name -and $r.id -ne $gid) {
                $map[[string]$r.id] = [string]$r.name
            }
        }
        $script:DiscordGuildRolesCache[$gid] = @{ ts = [DateTime]::UtcNow; map = $map }
    } catch {}
    return $map
}

function Get-DiscordLanyardSummary([string]$uid) {
    if ($uid -notmatch '^\d{17,20}$') { return "" }
    try {
        $req = [Net.HttpWebRequest]::Create("https://api.lanyard.rest/v1/users/$uid")
        $req.Method = "GET"; $req.UserAgent = "mw_ai_bridge/2.0"; $req.KeepAlive = $false
        $req.Timeout = 1300; $req.ReadWriteTimeout = 1300
        $resp = $req.GetResponse()
        try {
            $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
            try { $lj = ($sr.ReadToEnd() | ConvertFrom-Json) } finally { $sr.Close() }
            if ($lj -and $lj.success -eq $true -and $lj.data) {
                $d = $lj.data
                $stMap = @{ online = "Online"; idle = "Rảnh"; dnd = "Bận"; offline = "Offline" }
                $st = if ($stMap.ContainsKey([string]$d.discord_status)) { $stMap[[string]$d.discord_status] } else { [string]$d.discord_status }
                $extra = ""
                if ($d.listening_to_spotify -eq $true -and $d.spotify -and $d.spotify.song) {
                    $extra = " • Spotify: $($d.spotify.song)"
                } elseif ($d.activities) {
                    foreach ($ac in @($d.activities)) {
                        if ($ac -and $ac.type -eq 0 -and $ac.name) { $extra = " • Chơi: $($ac.name)"; break }
                    }
                }
                return "Live: $st$extra"
            }
        } finally { $resp.Close() }
    } catch {}
    return ""
}

function Format-DiscordUserSummary($u, [string]$guildName = "", $memberObj = $null, [string]$guildId = "", [string]$extraNote = "") {
    $uid = [string]$u.id
    $uname = [string]$u.username
    $gname = if ($u.global_name) { [string]$u.global_name } else { "" }
    $disc = if ($u.discriminator -and $u.discriminator -ne "0") { "#$($u.discriminator)" } else { "" }
    $created = ConvertFrom-DiscordSnowflake $uid
    $flags = if ($null -ne $u.public_flags) { [int]$u.public_flags } elseif ($null -ne $u.flags) { [int]$u.flags } else { 0 }
    $badges = Format-DiscordBadges $flags
    $cosmetic = Get-DiscordCosmeticSignals $u
    $tagTxt = ""
    if ($u.primary_guild -and $u.primary_guild.tag) { $tagTxt = [string]$u.primary_guild.tag }
    elseif ($u.clan -and $u.clan.tag) { $tagTxt = [string]$u.clan.tag }

    $p1 = New-Object System.Collections.Generic.List[string]
    $hdr = if ($gname -and ($gname -ine $uname)) { "[Discord] @$uname$disc ($gname)" } else { "[Discord] @$uname$disc" }
    if ($u.bot -eq $true) { $hdr += " [BOT]" }
    $p1.Add($hdr)
    $p1.Add("ID: $uid")
    if ($created) { $p1.Add("Tạo: $created") }
    if ($tagTxt)  { $p1.Add("Tag: $tagTxt") }
    if ($badges)  { $p1.Add("Huy hiệu: $badges") }

    $p2 = New-Object System.Collections.Generic.List[string]
    if ($cosmetic) { $p2.Add($cosmetic) }
    if ($guildName) {
        $jStr = ""
        if ($memberObj -and $memberObj.joined_at) {
            try { $jStr = " (vào " + ([DateTimeOffset]::Parse([string]$memberObj.joined_at).UtcDateTime.AddHours(7).ToString("dd/MM/yyyy")) + ")" } catch {}
        }
        $nickStr = if ($memberObj -and $memberObj.nick) { " | Nick SV: $($memberObj.nick)" } else { "" }
        $p2.Add("SV: $guildName$jStr$nickStr")
        if ($memberObj -and $memberObj.roles -and $memberObj.roles.Count -gt 0 -and $guildId) {
            $rmap = Get-DiscordGuildRolesMap $guildId
            $rNames = New-Object System.Collections.Generic.List[string]
            foreach ($rid in @($memberObj.roles)) {
                if ($rmap.ContainsKey([string]$rid)) { $rNames.Add($rmap[[string]$rid]) }
                if ($rNames.Count -ge 4) { break }
            }
            if ($rNames.Count -gt 0) { $p2.Add("Roles: " + ($rNames -join ", ")) }
        }
        if ($memberObj -and $memberObj.premium_since) {
            try {
                $bDt = [DateTimeOffset]::Parse([string]$memberObj.premium_since).UtcDateTime.AddHours(7).ToString("dd/MM/yyyy")
                $p2.Add("Boost từ: $bDt")
            } catch {}
        }
        if ($memberObj -and $memberObj.communication_disabled_until) {
            try {
                $tUntil = [DateTimeOffset]::Parse([string]$memberObj.communication_disabled_until).UtcDateTime
                if ($tUntil -gt [DateTime]::UtcNow) {
                    $p2.Add("Đang Timeout đến " + $tUntil.AddHours(7).ToString("HH:mm dd/MM"))
                }
            } catch {}
        }
        if ($memberObj -and $memberObj.unusual_dm_activity_until) { $p2.Add("Cảnh báo spam DM") }
    }
    if ($extraNote) { $p2.Add($extraNote) }

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add((Safe-TruncateUtf16 ($p1 -join " | ") 188))
    if ($p2.Count -gt 0) {
        $lines.Add((Safe-TruncateUtf16 ("[Dis+] " + ($p2 -join " | ")) 188))
    }
    return @($lines)
}

function Get-DiscordProfile([string]$rawQuery) {
    $q = ([string]$rawQuery).Trim().Trim('"', "'", ',', '!', ';')
    if (-not $q) { return @("Thiếu ID, username hoặc link mời Discord cần tra.") }

    # 1. Link / ma moi server Discord (discord.gg/code hoac discord.com/invite/code)
    if ($q -match '(?i)(?:discord\.gg|discord(?:app)?\.com/invite)/([A-Za-z0-9-]+)') {
        $code = $Matches[1]
        $iKey = $code.ToLower()
        if ($script:DiscordInviteCache.ContainsKey($iKey)) {
            $ce = $script:DiscordInviteCache[$iKey]
            if (([DateTime]::UtcNow - $ce.ts).TotalMinutes -lt 3) { return $ce.val }
        }
        try {
            $inv = Invoke-DiscordApiGet "/invites/$code`?with_counts=true&with_expiration=true" $false
            if ($inv -and $inv.guild) {
                $g = $inv.guild
                $gn = [string]$g.name; $gid = [string]$g.id
                $mc = if ($null -ne $inv.approximate_member_count) { Format-ExactInt ([int64]$inv.approximate_member_count) } else { "?" }
                $oc = if ($null -ne $inv.approximate_presence_count) { Format-ExactInt ([int64]$inv.approximate_presence_count) } else { "?" }
                $gCreated = ConvertFrom-DiscordSnowflake $gid
                $boosts = if ($null -ne $g.premium_subscription_count) { [int]$g.premium_subscription_count } else { 0 }
                $feats = New-Object System.Collections.Generic.List[string]
                if ($g.features) {
                    if ($g.features -contains "VERIFIED")  { $feats.Add("Xác minh") }
                    if ($g.features -contains "PARTNERED") { $feats.Add("Partner") }
                    if ($g.features -contains "COMMUNITY") { $feats.Add("Cộng đồng") }
                }
                if ($g.vanity_url_code) { $feats.Add("Vanity: /$($g.vanity_url_code)") }
                if ($boosts -gt 0)      { $feats.Add("$boosts Boost") }
                $invBy = ""
                if ($inv.inviter -and $inv.inviter.username) {
                    $invBy = "Mời bởi: @$($inv.inviter.username) ($($inv.inviter.id))"
                }
                $chTxt = if ($inv.channel -and $inv.channel.name) { "Kênh: #$($inv.channel.name)" } else { "" }
                $expTxt = if ($inv.expires_at) {
                    try { "Hết hạn: " + ([DateTimeOffset]::Parse([string]$inv.expires_at).UtcDateTime.AddHours(7).ToString("dd/MM HH:mm")) } catch { "" }
                } else { "Vĩnh viễn" }
                $descTxt = if ($g.description) { ([string]$g.description -replace '\s+', ' ').Trim() } else { "" }

                $l1 = "[Discord SV] $gn (ID: $gid) | $mc TV ($oc online)" + $(if ($gCreated) { " | Tạo: $gCreated" } else { "" })
                $p2 = New-Object System.Collections.Generic.List[string]
                if ($feats.Count -gt 0) { $p2.Add(($feats -join ", ")) }
                if ($chTxt)  { $p2.Add($chTxt) }
                if ($invBy)  { $p2.Add($invBy) }
                if ($expTxt) { $p2.Add($expTxt) }
                if ($descTxt) { $p2.Add("Mô tả: " + (Safe-TruncateUtf16 $descTxt 65)) }
                $resInv = @((Safe-TruncateUtf16 $l1 188))
                if ($p2.Count -gt 0) { $resInv += (Safe-TruncateUtf16 ("[SV+] " + ($p2 -join " | ")) 188) }
                $script:DiscordInviteCache[$iKey] = @{ ts = [DateTime]::UtcNow; val = $resInv }
                return $resInv
            }
        } catch {
            $sc = Get-HttpStatus $_.Exception
            if ($sc -eq 404) { return @("Link mời Discord '$code' không tồn tại hoặc đã hết hạn.") }
            return @("Không tra được link mời Discord '$code' (HTTP $sc).")
        }
    }

    # 2. Tra truc tiep theo Link /users/<id>, mention <@id>, hoac Discord Snowflake ID (17-20 chu so)
    $cleanId = $q
    if ($cleanId -match '(?i)discord(?:app)?\.com/users/(\d{17,20})') { $cleanId = $Matches[1] }
    else { $cleanId = ($cleanId -replace '^<@!?(\d+)>$', '$1').Trim() }
    if ($cleanId -match '^\d{17,20}$') {
        if ($script:DiscordUserCache.ContainsKey($cleanId)) {
            $ce = $script:DiscordUserCache[$cleanId]
            if (([DateTime]::UtcNow - $ce.ts).TotalMinutes -lt 5) { return $ce.val }
        }
        $tok = Get-DiscordBotToken
        if (-not $tok) { return @("Chưa có Bot Token (token.txt) để tra Discord ID $cleanId.") }
        try {
            $uObj = Invoke-DiscordApiGet "/users/$cleanId" $true
            if ($uObj -and $uObj.id) {
                # Kiem tra cheo trong cac server chung cua bot de lay nick/roles/boost/ngay vao
                $sharedGName = ""; $sharedGId = ""; $sharedMem = $null
                try {
                    if ($null -eq $script:DiscordGuildCache -or ([DateTime]::UtcNow - $script:DiscordGuildCacheTs).TotalMinutes -ge 5) {
                        $gs = Invoke-DiscordApiGet "/users/@me/guilds" $true
                        if ($gs) { $script:DiscordGuildCache = @($gs); $script:DiscordGuildCacheTs = [DateTime]::UtcNow }
                    }
                    foreach ($g in @($script:DiscordGuildCache)) {
                        if (-not $g.id) { continue }
                        try {
                            $mObj = Invoke-DiscordApiGet "/guilds/$($g.id)/members/$cleanId" $true 4000
                            if ($mObj -and $mObj.user) {
                                $sharedMem = $mObj; $sharedGName = [string]$g.name; $sharedGId = [string]$g.id
                                break
                            }
                        } catch {}
                    }
                } catch {}

                $extraNotes = New-Object System.Collections.Generic.List[string]
                # Neu la Bot -> doc them mo ta tu public /applications/{id}/rpc
                if ($uObj.bot -eq $true) {
                    try {
                        $appRpc = Invoke-DiscordApiGet "/applications/$cleanId/rpc" $false 3000
                        if ($appRpc) {
                            $pubTxt = if ($appRpc.bot_public -eq $true) { "Public Bot" } else { "Private Bot" }
                            $descA = if ($appRpc.description) { " — " + (Safe-TruncateUtf16 (([string]$appRpc.description) -replace '\s+', ' ').Trim() 55) } else { "" }
                            $extraNotes.Add("$pubTxt$descA")
                        }
                    } catch {}
                } else {
                    $lan = Get-DiscordLanyardSummary $cleanId
                    if ($lan) { $extraNotes.Add($lan) }
                }

                $sumLines = Format-DiscordUserSummary $uObj $sharedGName $sharedMem $sharedGId ($extraNotes -join " | ")
                if ($script:DiscordUserCache.Count -gt 120) { $script:DiscordUserCache.Clear() }
                $script:DiscordUserCache[$cleanId] = @{ ts = [DateTime]::UtcNow; val = $sumLines }
                return $sumLines
            }
        } catch {
            $sc = Get-HttpStatus $_.Exception
            if ($sc -eq 404) {
                # Thu xem Snowflake nay co phai la Server ID bat Widget cong khai khong
                try {
                    $wObj = Invoke-DiscordApiGet "/guilds/$cleanId/widget.json" $false 3500
                    if ($wObj -and $wObj.name) {
                        $wOnl = if ($null -ne $wObj.presence_count) { [string]$wObj.presence_count } else { "?" }
                        $wCh = if ($wObj.channels) { @($wObj.channels).Count } else { 0 }
                        $wInv = if ($wObj.instant_invite) { " | Invite: $($wObj.instant_invite)" } else { "" }
                        $wCre = ConvertFrom-DiscordSnowflake $cleanId
                        $wLine = "[Discord SV Widget] $($wObj.name) (ID: $cleanId) | $wOnl online | $wCh kênh voice | Tạo: $wCre$wInv"
                        return @((Safe-TruncateUtf16 $wLine 188))
                    }
                } catch {}
                return @("Không tìm thấy người dùng hoặc Server Widget Discord ID $cleanId (ngày Snowflake: $(ConvertFrom-DiscordSnowflake $cleanId)).")
            }
            return @("Lỗi tra Discord ID $cleanId (HTTP $sc).")
        }
    }

    # 3. Tra theo username (@handle) trong cac server chung voi bot (tach bach exact vs gan dung)
    $handle = $q.TrimStart('@').TrimEnd('/', '?', '.', ',', '!', ';', ':').ToLower()
    if ($handle -notmatch '^[a-z0-9._]{2,32}$') {
        return @("Tên Discord '$rawQuery' không hợp lệ (chỉ gồm chữ, số, dấu chấm, gạch dưới, link mời hoặc ID 17-20 số).")
    }
    $tok = Get-DiscordBotToken
    $fuzzyMember = $null; $fuzzyGuild = ""; $fuzzyGid = ""
    if ($tok) {
        try {
            if ($null -eq $script:DiscordGuildCache -or ([DateTime]::UtcNow - $script:DiscordGuildCacheTs).TotalMinutes -ge 5) {
                $gs = Invoke-DiscordApiGet "/users/@me/guilds" $true
                if ($gs) { $script:DiscordGuildCache = @($gs); $script:DiscordGuildCacheTs = [DateTime]::UtcNow }
            }
            if ($script:DiscordGuildCache) {
                foreach ($g in $script:DiscordGuildCache) {
                    if (-not $g.id) { continue }
                    try {
                        $mems = Invoke-DiscordApiGet ("/guilds/" + $g.id + "/members/search?query=" + [Uri]::EscapeDataString($handle) + "&limit=8") $true
                        foreach ($m in @($mems)) {
                            if ($m -and $m.user) {
                                $un = ([string]$m.user.username).ToLower()
                                if ($un -eq $handle) {
                                    $lan = Get-DiscordLanyardSummary ([string]$m.user.id)
                                    return (Format-DiscordUserSummary $m.user ([string]$g.name) $m ([string]$g.id) $lan)
                                }
                                if (-not $fuzzyMember) {
                                    $fuzzyMember = $m; $fuzzyGuild = [string]$g.name; $fuzzyGid = [string]$g.id
                                }
                            }
                        }
                    } catch {}
                }
            }
        } catch {}
    }

    # 4. Ngoai server chung: kiem tra ton tai toan cau qua endpoint unique-username cua Discord (cache 5 phut)
    $exactNote = ""
    if ($script:DiscordHandleCache.ContainsKey($handle)) {
        $ce = $script:DiscordHandleCache[$handle]
        if (([DateTime]::UtcNow - $ce.ts).TotalMinutes -lt 5) { $exactNote = $ce.val }
    }
    if (-not $exactNote) {
        try {
            $pUrl = "https://discord.com/api/v9/unique-username/username-attempt-unauthed"
            $pBody = [Text.Encoding]::UTF8.GetBytes((@{ username = $handle } | ConvertTo-Json -Compress))
            $req = [Net.HttpWebRequest]::Create($pUrl)
            $req.Method = "POST"
            $req.ContentType = "application/json"
            $req.UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
            $req.KeepAlive = $false; $req.Timeout = 6000; $req.ReadWriteTimeout = 6000
            $req.ContentLength = $pBody.Length
            $rs = $req.GetRequestStream()
            try { $rs.Write($pBody, 0, $pBody.Length) } finally { $rs.Close() }
            $resp = $req.GetResponse()
            try {
                $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
                try { $pj = ($sr.ReadToEnd() | ConvertFrom-Json) } finally { $sr.Close() }
            } finally { $resp.Close() }
            if ($pj -and $pj.taken -eq $true) {
                $exactNote = "[Discord] @${handle}: Tồn tại trên Discord (không chung server bot — gửi ID 17-20 số để xem chi tiết đầy đủ)."
                $script:DiscordHandleCache[$handle] = @{ ts = [DateTime]::UtcNow; val = $exactNote }
            } elseif ($pj -and $pj.taken -eq $false) {
                $exactNote = "[Discord] @${handle}: Không tồn tại (chưa ai đăng ký trên Discord)."
                $script:DiscordHandleCache[$handle] = @{ ts = [DateTime]::UtcNow; val = $exactNote }
            }
        } catch {
            $sc = Get-HttpStatus $_.Exception
            if ($sc -eq 429) {
                $exactNote = "[Discord] @${handle}: Không thấy trong server bot (Discord đang giới hạn kiểm tra tên, gửi ID 17-20 số để tra thẳng)."
            }
        }
    }
    if (-not $exactNote) {
        $exactNote = "[Discord] Không tìm thấy @$handle trong server chung với bot (gửi ID 17-20 số để tra trực tiếp)."
    }
    if ($fuzzyMember -and $fuzzyMember.user) {
        $fLine = "[Gợi ý gần đúng trong SV $fuzzyGuild] @$($fuzzyMember.user.username) (ID: $($fuzzyMember.user.id))"
        return @($exactNote, $fLine)
    }
    return @($exactNote)
}

$script:TikTokProfileCache = @{}

function Get-TikTokLiveExtra([string]$handle) {
    if (-not $handle) { return $null }
    try {
        $req = [Net.HttpWebRequest]::Create("https://www.tiktok.com/api-live/user/room/?aid=1988&sourceType=54&uniqueId=$([Uri]::EscapeDataString($handle))")
        $req.Method = "GET"
        $req.UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        $req.AutomaticDecompression = [Net.DecompressionMethods]::GZip -bor [Net.DecompressionMethods]::Deflate
        $req.KeepAlive = $false; $req.Timeout = 4500; $req.ReadWriteTimeout = 4500
        $resp = $req.GetResponse()
        $txt = ""
        try { $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8); try { $txt = $sr.ReadToEnd() } finally { $sr.Close() } } finally { $resp.Close() }
        $j = $txt | ConvertFrom-Json
        if ($j -and $j.statusCode -eq 0 -and $j.data -and $j.data.user) { return $j.data }
    } catch {}
    return $null
}

function Get-TikTokProfile([string]$rawQuery) {
    $q = ([string]$rawQuery).Trim().Trim('"', "'", ',', '!', ';')
    if (-not $q) { return @("Thiếu username hoặc link TikTok cần tra (VD: /AI check tiktok datvilla94).") }

    # 0. Truong hop nhap thang TikTok Numeric User ID (15-20 chu so)
    if ($q -match '^\d{15,20}$') {
        $dCre = ConvertFrom-TikTokSnowflakeDate $q $true
        if ($dCre) {
            return @("[TikTok ID] $q | Ngày tạo tài khoản (Snowflake): $dCre (gửi @username để xem FL/Tim/LIVE).")
        }
        return @("TikTok ID '$q' không nằm trong dải thời gian hợp lệ.")
    }

    # 1. Giai nen short-link (vt.tiktok.com / vm.tiktok.com / tiktok.com/t/...) de lay link day du
    if ($q -match '(?i)^https?://(?:(?:vt|vm)\.tiktok\.com/|(?:www\.|m\.)?tiktok\.com/t/)\S+') {
        try {
            $rReq = [Net.HttpWebRequest]::Create($q)
            $rReq.Method = "GET"
            $rReq.AllowAutoRedirect = $true
            $rReq.MaximumAutomaticRedirections = 5
            $rReq.UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
            $rReq.Timeout = 7000; $rReq.ReadWriteTimeout = 7000
            $rResp = $rReq.GetResponse()
            try {
                if ($rResp.ResponseUri -and $rResp.ResponseUri.AbsoluteUri) {
                    $q = $rResp.ResponseUri.AbsoluteUri
                }
            } finally { $rResp.Close() }
        } catch {}
    }

    # 1b. Neu la link video TikTok (/video/<id> hoac /photo/<id>) -> goi oEmbed + giai ma ngay dang + ho so chu kenh
    if ($q -match '(?i)tiktok\.com/@([A-Za-z0-9._]{2,24})/(?:video|photo)/(\d{15,20})') {
        $vAuthor = $Matches[1]; $vId = $Matches[2]
        $vDate = ConvertFrom-TikTokSnowflakeDate $vId $true
        $vTitle = ""; $vNick = ""
        try {
            $oeUrl = "https://www.tiktok.com/oembed?url=$([Uri]::EscapeDataString("https://www.tiktok.com/@$vAuthor/video/$vId"))"
            $oReq = [Net.HttpWebRequest]::Create($oeUrl)
            $oReq.Method = "GET"; $oReq.UserAgent = "Mozilla/5.0"; $oReq.KeepAlive = $false
            $oReq.Timeout = 5000; $oReq.ReadWriteTimeout = 5000
            $oResp = $oReq.GetResponse()
            try {
                $osr = New-Object IO.StreamReader($oResp.GetResponseStream(), [Text.Encoding]::UTF8)
                try { $oj = ($osr.ReadToEnd() | ConvertFrom-Json) } finally { $osr.Close() }
                if ($oj) {
                    if ($oj.title) { $vTitle = (([string]$oj.title) -replace '[\r\n]+', ' ' -replace '\s+', ' ').Trim() }
                    if ($oj.author_name) { $vNick = ([string]$oj.author_name).Trim() }
                }
            } finally { $oResp.Close() }
        } catch {}
        $vLine = "[TikTok Video] @$vAuthor" + $(if ($vNick -and $vNick -ine $vAuthor) { " ($vNick)" } else { "" }) + " | Đăng: $vDate | ID: $vId" + $(if ($vTitle) { " | Caption: " + (Safe-TruncateUtf16 $vTitle 65) } else { "" })
        $profLines = @(Get-TikTokProfile $vAuthor)
        $resV = @((Safe-TruncateUtf16 $vLine 188))
        if ($profLines.Count -gt 0 -and $profLines[0].StartsWith('[TikTok]')) { $resV += $profLines[0] }
        return $resV
    }

    $h = ""
    if ($q -match '(?i)tiktok\.com/@([A-Za-z0-9._]{2,24})') {
        $h = $Matches[1]
    } else {
        $h = $q.TrimStart('@').TrimEnd('/', '?', '.', ',', '!', ';', ':')
    }
    if ($h -notmatch '^[A-Za-z0-9._]{2,24}$') {
        return @("Tên TikTok '$rawQuery' không hợp lệ (chỉ gồm chữ, số, dấu chấm, gạch dưới, hoặc link tiktok.com/@...).")
    }
    $hKey = $h.ToLower()
    if ($script:TikTokProfileCache.ContainsKey($hKey)) {
        $ce = $script:TikTokProfileCache[$hKey]
        if (([DateTime]::UtcNow - $ce.ts).TotalMinutes -lt 5) { return $ce.val }
    }

    $ttId = ""; $ttUnique = $h; $ttNick = ""; $ttFl = ""; $ttFling = ""; $ttHeart = ""
    [int64]$flNum = -1; [int64]$heartNum = -1
    $ttPriv = ""; $ttVer = ""; $ttBio = ""; $found = $false; $embedFailed = $false; $lastCode = 0
    $videoListArr = @()

    # 2. Nguon chinh: tiktok.com/embed/@handle (khong dinh SlardarWAF, tra userInfo + 10 video moi nhat)
    try {
        $eUrl = "https://www.tiktok.com/embed/@$h"
        $req = [Net.HttpWebRequest]::Create($eUrl)
        $req.Method = "GET"
        $req.UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        $req.Headers.Add("Accept-Language", "vi-VN,vi;q=0.9,en-US;q=0.8")
        $req.AutomaticDecompression = [Net.DecompressionMethods]::GZip -bor [Net.DecompressionMethods]::Deflate
        $req.KeepAlive = $false; $req.Timeout = 8000; $req.ReadWriteTimeout = 8000
        $resp = $req.GetResponse()
        $html = ""
        try {
            $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
            try { $html = $sr.ReadToEnd() } finally { $sr.Close() }
        } finally { $resp.Close() }
        if ($html -match '<script id="__FRONTITY_CONNECT_STATE__"[^>]*>(.*?)</script>') {
            $j = $Matches[1] | ConvertFrom-Json
            if ($j -and $j.source -and $j.source.data) {
                $firstProp = $j.source.data.PSObject.Properties | Select-Object -First 1
                if ($firstProp -and $firstProp.Value) {
                    $ui = $firstProp.Value.userInfo
                    if ($ui -and ($ui.id -or $ui.uniqueId)) {
                        $found = $true
                        if ($ui.id)       { $ttId = [string]$ui.id }
                        if ($ui.uniqueId) { $ttUnique = [string]$ui.uniqueId }
                        if ($ui.nickname) { $ttNick = ([string]$ui.nickname -replace '[\r\n]+', ' ' -replace '\s+', ' ').Trim() }
                        if ($null -ne $ui.followerCount)  { $flNum = [int64]$ui.followerCount; $ttFl = Format-CompactCount $flNum }
                        if ($null -ne $ui.followingCount) { $ttFling = Format-CompactCount ([int64]$ui.followingCount) }
                        if ($null -ne $ui.heartCount)     { $heartNum = [int64]$ui.heartCount; $ttHeart = Format-CompactCount $heartNum }
                        if ($null -ne $ui.privateAccount) { $ttPriv = if ($ui.privateAccount -eq $true) { "Riêng tư" } else { "Công khai" } }
                        if ($ui.verified -eq $true)       { $ttVer = "Tích xanh" }
                        if ($ui.signature) {
                            $ttBio = ([string]$ui.signature -replace '[\r\n]+', ' ' -replace '\s+', ' ').Trim()
                        }
                    }
                    if ($firstProp.Value.videoList) {
                        $videoListArr = @($firstProp.Value.videoList)
                    }
                }
            }
        }
        if (-not $found) { $embedFailed = $true }
    } catch {
        $embedFailed = $true
        $lastCode = Get-HttpStatus $_.Exception
    }

    # 3. Tang bo sung: api-live/user/room (khong WAF -> lay FL chinh xac + trang thai DANG LIVE / lan LIVE cuoi + anchor level)
    $liveStr = ""
    if ((-not $found) -or $flNum -ge 900 -or $ttVer) {
        $lv = Get-TikTokLiveExtra $ttUnique
        if ($lv -and $lv.user) {
            $found = $true
            if (-not $ttId -and $lv.user.id) { $ttId = [string]$lv.user.id }
            if ($lv.user.uniqueId) { $ttUnique = [string]$lv.user.uniqueId }
            if (-not $ttNick -and $lv.user.nickname) { $ttNick = ([string]$lv.user.nickname -replace '[\r\n]+', ' ' -replace '\s+', ' ').Trim() }
            if ($lv.user.verified -eq $true) { $ttVer = "Tích xanh" }
            if (-not $ttPriv -and $null -ne $lv.user.secret) { $ttPriv = if ($lv.user.secret -eq $true) { "Riêng tư" } else { "Công khai" } }
            if (-not $ttBio -and $lv.user.signature) { $ttBio = ([string]$lv.user.signature -replace '[\r\n]+', ' ' -replace '\s+', ' ').Trim() }
            if ($lv.stats -and $null -ne $lv.stats.followerCount) {
                $flNum = [int64]$lv.stats.followerCount
                $ttFl = Format-ExactInt $flNum
            }
            if ($lv.stats -and $null -ne $lv.stats.followingCount -and (-not $ttFling)) {
                $ttFling = Format-ExactInt ([int64]$lv.stats.followingCount)
            }
            $lr = $lv.liveRoom
            $roomIdStr = if ($lv.user.roomId) { [string]$lv.user.roomId } else { "" }
            if ($lr -and $lr.status -eq 2) {
                $uc = if ($lr.liveRoomStats -and $null -ne $lr.liveRoomStats.userCount) { Format-CompactCount ([int64]$lr.liveRoomStats.userCount) } else { "?" }
                $lt = if ($lr.title) { " '$(Safe-TruncateUtf16 (([string]$lr.title) -replace '\s+', ' ').Trim() 28)'" } else { "" }
                $liveStr = "ĐANG LIVE ($uc mắt$lt)"
            } elseif ($lr -and $lr.startTime -and [int64]$lr.startTime -gt 1500000000) {
                $lDt = [DateTimeOffset]::FromUnixTimeSeconds([int64]$lr.startTime).UtcDateTime.AddHours(7).ToString("dd/MM/yyyy HH:mm")
                $ent = if ($lr.liveRoomStats -and $lr.liveRoomStats.enterCount -gt 0) { " ($(Format-CompactCount ([int64]$lr.liveRoomStats.enterCount)) lượt vào)" } else { "" }
                $liveStr = "Live cuối: $lDt$ent"
            } elseif ($roomIdStr -match '^\d{15,20}$') {
                $rDt = ConvertFrom-TikTokSnowflakeDate $roomIdStr $true
                if ($rDt) { $liveStr = "Live cuối: $rDt" }
            }
        }
    }

    # 4. Du phong: trang ho so chinh qua crawler OG meta (lay duoc ca acc rieng tu / khi embed tra 400; sua regex bat ca 2 thu tu thuoc tinh)
    if ((-not $found) -or (-not $ttNick)) {
        try {
            $pUrl = "https://www.tiktok.com/@$h"
            $req2 = [Net.HttpWebRequest]::Create($pUrl)
            $req2.Method = "GET"
            $req2.UserAgent = "facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)"
            $req2.AutomaticDecompression = [Net.DecompressionMethods]::GZip -bor [Net.DecompressionMethods]::Deflate
            $req2.KeepAlive = $false; $req2.Timeout = 8000; $req2.ReadWriteTimeout = 8000
            $resp2 = $req2.GetResponse()
            $html2 = ""
            try {
                $sr2 = New-Object IO.StreamReader($resp2.GetResponseStream(), [Text.Encoding]::UTF8)
                try { $html2 = $sr2.ReadToEnd() } finally { $sr2.Close() }
            } finally { $resp2.Close() }

            if (-not $ttId -and $html2 -match 'snssdk1180://user/profile/(\d+)') { $ttId = $Matches[1] }
            $ogT = ""; $ogD = ""
            if ($html2 -match '<meta[^>]+(?:property="og:title"[^>]+content="([^"]*)"|content="([^"]*)"[^>]+property="og:title")') {
                $ogT = [Net.WebUtility]::HtmlDecode($(if ($Matches[1]) { $Matches[1] } else { $Matches[2] }))
            } elseif ($html2 -match '<meta[^>]+(?:property="twitter:title"[^>]+content="([^"]*)"|name="twitter:title"[^>]+content="([^"]*)")') {
                $ogT = [Net.WebUtility]::HtmlDecode($(if ($Matches[1]) { $Matches[1] } else { $Matches[2] }))
            }
            if ($html2 -match '<meta[^>]+(?:property="og:description"[^>]+content="([^"]*)"|content="([^"]*)"[^>]+property="og:description")') {
                $ogD = [Net.WebUtility]::HtmlDecode($(if ($Matches[1]) { $Matches[1] } else { $Matches[2] }))
            }
            if ($ttId -or ($ogD -and $ogD -match 'Followers')) {
                $found = $true
                if (-not $ttNick -and $ogT -match '^(.*?)\s+on\s+TikTok$') { $ttNick = $Matches[1].Trim() }
                if (-not $ttFl -and $ogD -match '([0-9.,]+[KMBkmb]?)\s+Followers,\s*([0-9.,]+[KMBkmb]?)\s+Following,\s*([0-9.,]+[KMBkmb]?)\s+Likes') {
                    $ttFl = $Matches[1].ToUpper(); $ttFling = $Matches[2].ToUpper(); $ttHeart = $Matches[3].ToUpper()
                }
                if (-not $ttPriv -and $embedFailed) { $ttPriv = "Riêng tư/Ẩn nhúng" }
            }
        } catch {
            if ($lastCode -eq 0) { $lastCode = Get-HttpStatus $_.Exception }
        }
    }

    if (-not $found) {
        if ($lastCode -eq 400 -or $lastCode -eq 404 -or $lastCode -eq 0) {
            return @("Không tìm thấy tài khoản TikTok @$h.")
        }
        return @("Không tra được TikTok @$h lúc này (HTTP $lastCode).")
    }

    # 5. Phan tich videoList (toi da 10 clip gan nhat co san trong embed, 0 request them)
    $vidSummary = ""
    if ($videoListArr.Count -gt 0) {
        [int64]$sumPlay = 0; [int64]$maxPlay = 0; $newestVid = $null; [int64]$newestVidId = 0
        foreach ($v in $videoListArr) {
            if (-not $v) { continue }
            [int64]$pc = if ($null -ne $v.playCount) { [int64]$v.playCount } else { 0 }
            $sumPlay += $pc
            if ($pc -gt $maxPlay) { $maxPlay = $pc }
            if ($v.id -and ([string]$v.id) -match '^\d{15,20}$') {
                [int64]$vidNum = [int64]$v.id
                if ($vidNum -gt $newestVidId) { $newestVidId = $vidNum; $newestVid = $v }
            }
        }
        $avgPlay = [int64]([Math]::Round($sumPlay / [double]$videoListArr.Count))
        $vParts = New-Object System.Collections.Generic.List[string]
        if ($newestVid) {
            $nvDate = ConvertFrom-TikTokSnowflakeDate ([string]$newestVid.id) $false
            $nvPlay = if ($null -ne $newestVid.playCount) { Format-CompactCount ([int64]$newestVid.playCount) } else { "0" }
            $vParts.Add("Clip mới: $nvDate ($nvPlay view)")
        }
        $vParts.Add("TB $($videoListArr.Count) clip: $(Format-CompactCount $avgPlay) view (max $(Format-CompactCount $maxPlay))")
        $vidSummary = ($vParts -join " | ")
    }

    $diffTag = Update-SocialSnapshot "tt:$hKey" $flNum $ttNick $ttPriv $ttId

    $p1 = New-Object System.Collections.Generic.List[string]
    $hdr = if ($ttNick -and ($ttNick -ine $ttUnique)) { "[TikTok] @$ttUnique ($ttNick)" } else { "[TikTok] @$ttUnique" }
    $p1.Add($hdr)
    if ($ttFl -or $ttFling -or $ttHeart) {
        $stSegs = New-Object System.Collections.Generic.List[string]
        if ($ttFl)    { $stSegs.Add("$ttFl FL") }
        if ($ttFling) { $stSegs.Add("$ttFling Đang FL") }
        if ($ttHeart) { $stSegs.Add("$ttHeart Tim") }
        $p1.Add(($stSegs -join ", "))
    }
    if ($ttPriv) { $p1.Add($ttPriv) }
    if ($ttVer)  { $p1.Add($ttVer) }
    $createdDate = ConvertFrom-TikTokSnowflakeDate $ttId $false
    if ($createdDate) { $p1.Add("Tạo: $createdDate") }
    if ($ttId)        { $p1.Add("ID: $ttId") }

    $p2 = New-Object System.Collections.Generic.List[string]
    if ($liveStr)    { $p2.Add($liveStr) }
    if ($vidSummary) { $p2.Add($vidSummary) }
    if ($diffTag)    { $p2.Add($diffTag) }
    if ($ttBio)      { $p2.Add("Bio: " + (Safe-TruncateUtf16 $ttBio 75)) }

    $outLines = New-Object System.Collections.Generic.List[string]
    $outLines.Add((Safe-TruncateUtf16 ($p1 -join " | ") 188))
    if ($p2.Count -gt 0) {
        $outLines.Add((Safe-TruncateUtf16 ("[TT+] " + ($p2 -join " | ")) 188))
    }
    $arrOut = @($outLines)
    if ($script:TikTokProfileCache.Count -gt 120) { $script:TikTokProfileCache.Clear() }
    $script:TikTokProfileCache[$hKey] = @{ ts = [DateTime]::UtcNow; val = $arrOut }
    return $arrOut
}

function Invoke-SocialCombinedSoi([string]$targetSpec, [string]$rosterText = "", [hashtable]$recentMap = $null) {
    $t = ([string]$targetSpec).Trim()
    if (-not $t) { return @("Thiếu tên hoặc UID cần soi (VD: /AI soi <tên/UID>).") }
    $uid = Resolve-TargetUid $t $rosterText $recentMap
    if (-not $uid -and $t -match '\b(\d{5,12})\b') { $uid = Normalize-MwUid $Matches[1] }
    if (-not $uid) { return @("Không tìm thấy người chơi '$t' để soi đa nền tảng.") }

    $out = New-Object System.Collections.Generic.List[string]
    $d = Get-MwProfileCard $uid
    if ($d) {
        Record-PlayerSocialLinks $d.uid $d.nick $d.mood
        $altStr = if ($d.altList.Count -gt 0) { ($d.altList -join ", ") } else { "Không có" }
        $out.Add((Safe-TruncateUtf16 "[SOI MW] $($d.nick) ($($d.uid)) | $($d.status) | $($d.country) | $($d.gender) | Tạo: $($d.create) | Máy: $($d.osShort)" 188))
        $out.Add((Safe-TruncateUtf16 "[MW+] Coin: $($d.coin) | Bean: $($d.bean) | Nạp: $($d.coinTot) | Acc trùng ($($d.altTotal)): $altStr" 188))
    }
    $moodH = if ($d) { Extract-SocialHandlesFromMood $d.mood } else { @{ ig = ""; dis = ""; tt = "" } }
    $saved = if ($script:SocialDb.links.ContainsKey($uid)) { $script:SocialDb.links[$uid] } else { $null }
    $igH  = if ($moodH.ig)  { $moodH.ig }  elseif ($saved -and $saved.ig)  { $saved.ig }  else { "" }
    $disH = if ($moodH.dis) { $moodH.dis } elseif ($saved -and $saved.dis) { $saved.dis } else { "" }
    $ttH  = if ($moodH.tt)  { $moodH.tt }  elseif ($saved -and $saved.tt)  { $saved.tt }  else { "" }
    if (Test-IsOwnerUin $uid) {
        if (-not $disH) { $disH = "1133687971560816681" }
    }
    if ($igH) {
        $igR = @(Get-InstagramProfile $igH)
        if ($igR.Count -gt 0) { $out.Add($igR[0]) }
    }
    if ($disH) {
        $disR = @(Get-DiscordProfile $disH)
        if ($disR.Count -gt 0) { $out.Add($disR[0]) }
    }
    if ($ttH) {
        $ttR = @(Get-TikTokProfile $ttH)
        if ($ttR.Count -gt 0) { $out.Add($ttR[0]) }
    }
    if (-not $igH -and -not $disH -and -not $ttH) {
        $mShow = if ($d -and $d.mood) { $d.mood } else { "trống" }
        $out.Add((Safe-TruncateUtf16 "[MXH] Chưa thấy liên kết IG/Discord/TikTok trong tâm trạng ($mShow)." 188))
    }
    return @($out)
}

function Invoke-SocialAiAnalysis([string]$platform, [string]$targetArg, [string]$userQuestion, [bool]$isOwner) {
    $rawLines = switch ($platform) {
        "ig"      { @(Get-InstagramProfile $targetArg) }
        "discord" { @(Get-DiscordProfile $targetArg) }
        "tiktok"  { @(Get-TikTokProfile $targetArg) }
        default   { @() }
    }
    $dataText = ($rawLines -join " || ")
    if (-not $dataText -or $dataText -match '^Không tìm thấy|^Tên .* không hợp lệ|^Thiếu ') {
        return $rawLines
    }
    if (-not (Get-LlmKey)) { return $rawLines }
    $ownerCallName = Get-OwnerDisplayName
    $sysA = if ($isOwner) {
        "Em là trợ lý AI của $ownerCallName. Nhận dữ liệu thật vừa tra từ $platform, hãy phân tích ngắn gọn, sắc bén (<= 165 ký tự, tiếng Việt có dấu, không markdown, không emoji, gọi đúng tên $ownerCallName xưng em, cấm gọi Onii-chan hay chủ nhân) dựa ĐÚNG trên số liệu thật (tuổi acc, FL/Đang FL, Tim/view, Story/LIVE, Nitro/Badge) để trả lời câu hỏi. Trả JSON duy nhất: {`"reply`":`"...`"}"
    } else {
        "Bạn là trợ lý phân tích dữ liệu mạng xã hội sắc bén, lạnh lùng. Nhận dữ liệu thật vừa tra từ $platform, phân tích ngắn gọn (<= 165 ký tự, tiếng Việt có dấu, không markdown, không emoji) dựa ĐÚNG trên số liệu thật để trả lời câu hỏi. Trả JSON duy nhất: {`"reply`":`"...`"}"
    }
    $usrA = "Dữ liệu thật vừa tra:`n$dataText`nCâu hỏi: $userQuestion"
    $aiLine = ""
    foreach ($m in $ActiveChain) {
        try {
            $raw = Invoke-LlmRawText $m $sysA $usrA 180 0.35 3200 0 1
            if (-not $raw) { continue }
            $c = ([string]$raw) -replace '(?s)<think>.*?</think>', ''
            $c = $c.Trim() -replace '^```[a-zA-Z]*\s*', '' -replace '\s*```$', ''
            if ($c -match '(?s)(\{.*\})') { $c = $Matches[1] }
            $p = $c | ConvertFrom-Json
            if ($p -and $p.reply -and (-not (Test-IsUnaccentedVnReply ([string]$p.reply)))) {
                $aiLine = "[AI Phân tích] " + ([string]$p.reply).Replace('$','').Replace('**','').Trim()
                break
            }
        } catch {}
    }
    if ($aiLine) { return @($rawLines[0], (Safe-TruncateUtf16 $aiLine 188)) }
    return $rawLines
}

if (-not ("MwAiVoiceRunner" -as [type])) {
    Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public static class MwAiVoiceRunner {
    private static readonly object _lk = new object();
    private static readonly object _uidFileLk = new object();

    public static void RegisterLocalGuardUid(string dirPath, string uid, int pid) {
        if (string.IsNullOrEmpty(dirPath) || string.IsNullOrEmpty(uid) || pid <= 0) return;
        lock (_uidFileLk) {
            bool taken = false;
            Mutex mx = null;
            try {
                mx = new Mutex(false, "Local\\MwLocalMusicUidLock");
                try { taken = mx.WaitOne(2000); } catch (AbandonedMutexException) { taken = true; }
                string path = Path.Combine(dirPath, "mw_local_music_uid.txt");
                var keep = new List<string>();
                if (File.Exists(path)) {
                    foreach (string raw in File.ReadAllLines(path)) {
                        string ln = (raw ?? "").Trim();
                        int bar = ln.IndexOf('|');
                        if (bar <= 0) continue;
                        string oldU = ln.Substring(0, bar).Trim();
                        int oldPid = 0;
                        if (!int.TryParse(ln.Substring(bar + 1).Trim(), out oldPid) || oldPid <= 0) continue;
                        if (oldPid == pid && oldU == uid) continue;
                        try {
                            using (var pr = Process.GetProcessById(oldPid)) {
                                if (!pr.HasExited) keep.Add(oldU + "|" + oldPid.ToString());
                            }
                        } catch {}
                    }
                }
                keep.Add(uid + "|" + pid.ToString());
                File.WriteAllText(path, string.Join("\r\n", keep.ToArray()) + "\r\n", new UTF8Encoding(false));
            } catch {} finally {
                if (mx != null) {
                    if (taken) { try { mx.ReleaseMutex(); } catch {} }
                    try { mx.Dispose(); } catch {}
                }
            }
        }
    }

    public static void PruneLocalGuardUids(string dirPath) {
        if (string.IsNullOrEmpty(dirPath)) return;
        lock (_uidFileLk) {
            bool taken = false;
            Mutex mx = null;
            try {
                mx = new Mutex(false, "Local\\MwLocalMusicUidLock");
                try { taken = mx.WaitOne(2000); } catch (AbandonedMutexException) { taken = true; }
                string path = Path.Combine(dirPath, "mw_local_music_uid.txt");
                if (!File.Exists(path)) return;
                var keep = new List<string>();
                foreach (string raw in File.ReadAllLines(path)) {
                    string ln = (raw ?? "").Trim();
                    int bar = ln.IndexOf('|');
                    if (bar <= 0) continue;
                    string oldU = ln.Substring(0, bar).Trim();
                    int oldPid = 0;
                    if (!int.TryParse(ln.Substring(bar + 1).Trim(), out oldPid) || oldPid <= 0) continue;
                    try {
                        using (var pr = Process.GetProcessById(oldPid)) {
                            if (!pr.HasExited) keep.Add(oldU + "|" + oldPid.ToString());
                        }
                    } catch {}
                }
                if (keep.Count > 0) {
                    File.WriteAllText(path, string.Join("\r\n", keep.ToArray()) + "\r\n", new UTF8Encoding(false));
                } else {
                    try { File.Delete(path); } catch {}
                }
            } catch {} finally {
                if (mx != null) {
                    if (taken) { try { mx.ReleaseMutex(); } catch {} }
                    try { mx.Dispose(); } catch {}
                }
            }
        }
    }
    private static Process _proc = null;
    private static Process _relayProc = null;
    private static Process _localListenProc = null;
    private static Process _remoteRelayProc = null;
    private static bool _twoWayOn = false;
    private static string _relayChannel = "";
    private static string _audioFlow = "";
    private static string _relayFlow = "";
    private static string _relayFlowRev = "";
    private static string _localListenUin = "";
    private static string _remoteRelayUin = "";
    private static string _localRelayUin = "";
    private static int _relayVol = 75;
    private static int _gen = 0;
    private static string _owner = "";
    private static string _chan = "";
    private static string _spoof = "";
    private static bool _isDe = true;
    private static DateTime _startUtc = DateTime.MinValue;
    private static DateTime _lastBeatUtc = DateTime.MinValue;
    private static string _membersJson = "[]";
    private static string _roomLabel = "";

    public static bool IsAlive() {
        lock (_lk) {
            return _proc != null && !_proc.HasExited;
        }
    }

    public static int ActivePid() {
        lock (_lk) {
            try { return (_proc != null && !_proc.HasExited) ? _proc.Id : 0; } catch { return 0; }
        }
    }

    public static string GetOwner() { lock (_lk) { return _owner; } }
    public static string GetChannel() { lock (_lk) { return _chan; } }
    public static string GetSpoof() { lock (_lk) { return _spoof; } }
    public static bool GetIsDe() { lock (_lk) { return _isDe; } }
    public static int UptimeSec() {
        lock (_lk) {
            if (_proc == null || _proc.HasExited || _startUtc == DateTime.MinValue) return 0;
            return (int)Math.Max(0, (DateTime.UtcNow - _startUtc).TotalSeconds);
        }
    }
    public static string GetMembersJson() { lock (_lk) { return _membersJson; } }
    public static string GetRoomLabel() { lock (_lk) { return _roomLabel; } }
    public static bool IsRelayActive() { lock (_lk) { return _relayProc != null && !_relayProc.HasExited; } }
    public static bool IsTwoWayActive() {
        lock (_lk) {
            return _twoWayOn
                && _proc != null && !_proc.HasExited
                && _relayProc != null && !_relayProc.HasExited
                && _localListenProc != null && !_localListenProc.HasExited
                && _remoteRelayProc != null && !_remoteRelayProc.HasExited;
        }
    }
    public static int GetRelayVol() { lock (_lk) { return _relayVol; } }
    public static bool SetRelayVol(int vol) {
        int v = Math.Max(0, Math.Min(200, vol));
        Process rp1 = null;
        Process rp2 = null;
        lock (_lk) {
            _relayVol = v;
            rp1 = _relayProc;
            rp2 = _remoteRelayProc;
        }
        bool any = false;
        foreach (var rp in new[] { rp1, rp2 }) {
            if (rp == null) continue;
            try {
                if (!rp.HasExited) {
                    rp.StandardInput.WriteLine("VOL " + v);
                    rp.StandardInput.Flush();
                    any = true;
                }
            } catch {}
        }
        return any;
    }
    public static string GetRelayChannel() { lock (_lk) { return _relayChannel; } }
    public static string GetAudioFlow() { lock (_lk) { return _audioFlow; } }
    public static string GetRelayFlow() { lock (_lk) { return _relayFlow; } }
    public static string GetRelayFlowRev() { lock (_lk) { return _relayFlowRev; } }
    public static string GetTwoWayInfo() {
        lock (_lk) {
            bool alive2 = _twoWayOn
                && _proc != null && !_proc.HasExited
                && _relayProc != null && !_relayProc.HasExited
                && _localListenProc != null && !_localListenProc.HasExited
                && _remoteRelayProc != null && !_remoteRelayProc.HasExited;
            int up = (_startUtc == DateTime.MinValue) ? 0 : (int)Math.Max(0, (DateTime.UtcNow - _startUtc).TotalSeconds);
            return (alive2 ? "1" : "0") + "|" + _owner + "|" + _relayVol + "|" + up + "|" + _spoof + "|" + _localRelayUin + "|" + _localListenUin + "|" + _remoteRelayUin;
        }
    }
    public static void SetRoomLabel(string lbl) { lock (_lk) { _roomLabel = lbl ?? ""; } }
    public static string GetLastBeatLocal() {
        lock (_lk) {
            if (_lastBeatUtc == DateTime.MinValue) return DateTime.Now.ToString("HH:mm:ss");
            return _lastBeatUtc.ToLocalTime().ToString("HH:mm:ss");
        }
    }

    public static bool Stop() {
        Process p1 = null;
        Process p2 = null;
        Process p3 = null;
        Process p4 = null;
        lock (_lk) {
            Interlocked.Increment(ref _gen);
            p1 = _proc;
            p2 = _relayProc;
            p3 = _localListenProc;
            p4 = _remoteRelayProc;
            _proc = null;
            _relayProc = null;
            _localListenProc = null;
            _remoteRelayProc = null;
            _twoWayOn = false;
            _relayChannel = "";
            _audioFlow = "";
            _relayFlow = "";
            _relayFlowRev = "";
            _localListenUin = "";
            _remoteRelayUin = "";
            _localRelayUin = "";
            _owner = "";
            _chan = "";
            _spoof = "";
            _isDe = false;
            _startUtc = DateTime.MinValue;
            _lastBeatUtc = DateTime.MinValue;
            _membersJson = "[]";
            _roomLabel = "";
        }
        bool wasAlive = false;
        foreach (var proc in new[] { p1, p2, p3, p4 }) {
            if (proc == null) continue;
            try {
                if (!proc.HasExited) {
                    wasAlive = true;
                    try { proc.StandardInput.WriteLine("STOP"); proc.StandardInput.Flush(); } catch {}
                    if (!proc.WaitForExit(600)) {
                        try { proc.Kill(); } catch {}
                    }
                }
            } catch {}
            try { proc.Dispose(); } catch {}
        }
        return wasAlive;
    }

    public static string StartBridgeListener(string exePath, string remoteChannelId, string spoofUin, string roomOwner, bool isDe, string localChannelId, string relayUin, int vol, int timeoutMs) {
        Stop();
        int myGen;
        lock (_lk) { myGen = _gen; }

        bool useRelay = (!string.IsNullOrEmpty(localChannelId) && !string.Equals(localChannelId, remoteChannelId, StringComparison.OrdinalIgnoreCase));
        string pipeName = "mw_vrelay_" + Process.GetCurrentProcess().Id + "_" + myGen;
        Process rp = null;
        if (useRelay) {
            try {
                var rpsi = new ProcessStartInfo();
                rpsi.FileName = exePath;
                rpsi.WorkingDirectory = Path.GetDirectoryName(exePath);
                rpsi.Arguments = "--relay-pipe \"" + pipeName + "\" \"" + localChannelId + "\" " + relayUin + " " + vol;
                rpsi.UseShellExecute = false;
                rpsi.CreateNoWindow = true;
                rpsi.RedirectStandardInput = true;
                rpsi.RedirectStandardOutput = true;
                rpsi.RedirectStandardError = false;
                rp = Process.Start(rpsi);
                RegisterLocalGuardUid(Path.GetDirectoryName(exePath), relayUin, rp.Id);
                var rpRef = rp;
                var rpReady = new ManualResetEventSlim(false);
                bool rpOk = false;
                var rpDrain = new Thread(() => {
                    try {
                        string ln;
                        while ((ln = rpRef.StandardOutput.ReadLine()) != null) {
                            if (!rpReady.IsSet && (ln.StartsWith("RELAY_READY ") || ln.StartsWith("ERR"))) {
                                if (ln.StartsWith("RELAY_READY ")) rpOk = true;
                                rpReady.Set();
                            } else if (ln.StartsWith("RELAY_FLOW ") || ln.StartsWith("BEAT ")) {
                                lock (_lk) { if (_gen == myGen) _relayFlow = ln; }
                            }
                        }
                    } catch {}
                    finally { if (!rpReady.IsSet) rpReady.Set(); }
                });
                rpDrain.IsBackground = true;
                rpDrain.Start();
                rpReady.Wait(5500);
                if (!rpOk || rp.HasExited) {
                    try { if (!rp.HasExited) rp.Kill(); rp.Dispose(); } catch {}
                    rp = null;
                    useRelay = false;
                }
            } catch {
                try { if (rp != null) { if (!rp.HasExited) rp.Kill(); rp.Dispose(); } } catch {}
                rp = null;
                useRelay = false;
            }
        }

        Process p = null;
        string firstStatus = "";
        var readyEvt = new ManualResetEventSlim(false);
        try {
            var psi = new ProcessStartInfo();
            psi.FileName = exePath;
            psi.WorkingDirectory = Path.GetDirectoryName(exePath);
            psi.Arguments = useRelay
                ? ("--listen-pipe \"" + pipeName + "\" \"" + remoteChannelId + "\" " + spoofUin + " 3")
                : ("\"" + remoteChannelId + "\" " + spoofUin + " 3");
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.RedirectStandardInput = true;
            psi.RedirectStandardOutput = true;
            psi.RedirectStandardError = false;
            p = Process.Start(psi);
            if (p != null) RegisterLocalGuardUid(Path.GetDirectoryName(exePath), spoofUin, p.Id);

            var procRef = p;
            var drainThread = new Thread(() => {
                try {
                    string ln;
                    while ((ln = procRef.StandardOutput.ReadLine()) != null) {
                        if (!readyEvt.IsSet && (ln.StartsWith("READY ") || ln.StartsWith("ERR"))) {
                            firstStatus = ln;
                            if (ln.StartsWith("READY ")) {
                                int lb = ln.IndexOf('[');
                                if (lb >= 0) {
                                    lock (_lk) {
                                        if (_gen == myGen) {
                                            _membersJson = ln.Substring(lb).Trim();
                                            _lastBeatUtc = DateTime.UtcNow;
                                        }
                                    }
                                }
                            }
                            readyEvt.Set();
                        } else if (ln.StartsWith("MEMBERS ") || ln.StartsWith("STATE ")) {
                            int lb = ln.IndexOf('[');
                            int rb = ln.LastIndexOf(']');
                            if (lb >= 0 && rb > lb) {
                                lock (_lk) {
                                    if (_gen == myGen) {
                                        _membersJson = ln.Substring(lb, rb - lb + 1).Trim();
                                        _lastBeatUtc = DateTime.UtcNow;
                                    }
                                }
                            }
                        } else if (ln.StartsWith("AUDIO_FLOW ")) {
                            lock (_lk) { if (_gen == myGen) _audioFlow = ln; }
                        } else if (ln.StartsWith("BEAT")) {
                            lock (_lk) {
                                if (_gen == myGen) _lastBeatUtc = DateTime.UtcNow;
                            }
                        }
                    }
                } catch {}
                finally {
                    if (!readyEvt.IsSet) readyEvt.Set();
                }
            });
            drainThread.IsBackground = true;
            drainThread.Start();

            readyEvt.Wait(timeoutMs);
            if (firstStatus != null && firstStatus.StartsWith("READY ")) {
                bool keep = false;
                lock (_lk) {
                    if (_gen == myGen && !p.HasExited) {
                        _proc = p;
                        _relayProc = rp;
                        _relayVol = Math.Max(0, Math.Min(200, vol));
                        _relayChannel = useRelay ? localChannelId : "";
                        _owner = roomOwner;
                        _chan = remoteChannelId;
                        _spoof = spoofUin;
                        _isDe = isDe;
                        _startUtc = DateTime.UtcNow;
                        _lastBeatUtc = DateTime.UtcNow;
                        int lb0 = firstStatus.IndexOf('[');
                        if (lb0 >= 0) _membersJson = firstStatus.Substring(lb0).Trim();
                        keep = true;
                    }
                }
                if (keep) return firstStatus;
            }
        } catch (Exception ex) {
            firstStatus = "ERR " + ex.Message;
        }
        foreach (var proc in new[] { p, rp }) {
            if (proc == null) continue;
            try {
                if (!proc.HasExited) {
                    try { proc.StandardInput.WriteLine("STOP"); proc.StandardInput.Flush(); } catch {}
                    if (!proc.WaitForExit(300)) { try { proc.Kill(); } catch {} }
                }
                proc.Dispose();
            } catch {}
        }
        return string.IsNullOrEmpty(firstStatus) ? "ERR timeout" : firstStatus;
    }

    public static string StartTwoWayMicBridge(
        string exePath,
        string remoteChannelId,
        string remoteListenUin,
        string remoteRelayUin,
        string roomOwner,
        bool isDe,
        string localChannelId,
        string localListenUin,
        string localRelayUin,
        int vol,
        int timeoutMs
    ) {
        Stop();
        if (string.IsNullOrEmpty(localChannelId) || string.IsNullOrEmpty(remoteChannelId) ||
            string.Equals(localChannelId, remoteChannelId, StringComparison.OrdinalIgnoreCase)) {
            return "ERR same_or_missing_channel";
        }
        int myGen;
        lock (_lk) { myGen = _gen; }

        int useVol = Math.Max(0, Math.Min(200, vol));
        int pid = Process.GetCurrentProcess().Id;
        string pipeBA = "mw_v2w_ba_" + pid + "_" + myGen;
        string pipeAB = "mw_v2w_ab_" + pid + "_" + myGen;

        Process rpA = null; // Leg 1 relay: Remote B -> Local A (localRelayUin on localChannelId)
        Process lpB = null; // Leg 1 listen: Remote B (remoteListenUin on remoteChannelId, excludes remoteRelayUin)
        Process rpB = null; // Leg 2 relay: Local A -> Remote B (remoteRelayUin on remoteChannelId)
        Process lpA = null; // Leg 2 listen: Local A (localListenUin on localChannelId, excludes localRelayUin)
        string errMsg = "";
        string membersInit = "[]";

        Func<string, Process> launchProc = (string args) => {
            var psi = new ProcessStartInfo();
            psi.FileName = exePath;
            psi.WorkingDirectory = Path.GetDirectoryName(exePath);
            psi.Arguments = args;
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.RedirectStandardInput = true;
            psi.RedirectStandardOutput = true;
            psi.RedirectStandardError = false;
            return Process.Start(psi);
        };

        try {
            // 1) Start Relay A (writes B->A audio into Local Room A) and whitelist its UID for --guard
            rpA = launchProc("--relay-pipe \"" + pipeBA + "\" \"" + localChannelId + "\" " + localRelayUin + " " + useVol);
            RegisterLocalGuardUid(Path.GetDirectoryName(exePath), localRelayUin, rpA.Id);
            var rpAReady = new ManualResetEventSlim(false);
            bool rpAOk = false;
            var rpARef = rpA;
            var tRpA = new Thread(() => {
                try {
                    string ln;
                    while ((ln = rpARef.StandardOutput.ReadLine()) != null) {
                        if (!rpAReady.IsSet && (ln.StartsWith("RELAY_READY ") || ln.StartsWith("ERR"))) {
                            if (ln.StartsWith("RELAY_READY ")) rpAOk = true;
                            else errMsg = "relayA:" + ln;
                            rpAReady.Set();
                        } else if (ln.StartsWith("RELAY_FLOW ") || ln.StartsWith("BEAT ")) {
                            lock (_lk) { if (_gen == myGen) _relayFlow = ln; }
                        }
                    }
                } catch {}
                finally { if (!rpAReady.IsSet) rpAReady.Set(); }
            });
            tRpA.IsBackground = true;
            tRpA.Start();

            // 2) Start Relay B (writes A->B audio into Remote Room B) in parallel with Relay A!
            rpB = launchProc("--relay-pipe \"" + pipeAB + "\" \"" + remoteChannelId + "\" " + remoteRelayUin + " " + useVol);
            if (rpB != null) RegisterLocalGuardUid(Path.GetDirectoryName(exePath), remoteRelayUin, rpB.Id);
            var rpBReady = new ManualResetEventSlim(false);
            bool rpBOk = false;
            var rpBRef = rpB;
            var tRpB = new Thread(() => {
                try {
                    string ln;
                    while ((ln = rpBRef.StandardOutput.ReadLine()) != null) {
                        if (!rpBReady.IsSet && (ln.StartsWith("RELAY_READY ") || ln.StartsWith("ERR"))) {
                            if (ln.StartsWith("RELAY_READY ")) rpBOk = true;
                            else if (string.IsNullOrEmpty(errMsg)) errMsg = "relayB:" + ln;
                            rpBReady.Set();
                        } else if (ln.StartsWith("RELAY_FLOW ") || ln.StartsWith("BEAT ")) {
                            lock (_lk) { if (_gen == myGen) _relayFlowRev = ln; }
                        }
                    }
                } catch {}
                finally { if (!rpBReady.IsSet) rpBReady.Set(); }
            });
            tRpB.IsBackground = true;
            tRpB.Start();

            rpAReady.Wait(5500);
            rpBReady.Wait(5500);
            if (!rpAOk || rpA.HasExited) {
                errMsg = string.IsNullOrEmpty(errMsg) ? "ERR relayA_failed" : errMsg;
                throw new Exception(errMsg);
            }
            if (!rpBOk || rpB.HasExited) {
                errMsg = string.IsNullOrEmpty(errMsg) ? "ERR relayB_failed" : errMsg;
                throw new Exception(errMsg);
            }

            // 3) Start Listener B (Remote B -> pipeBA, EXCLUDING remoteRelayUin so A->B NEVER loops back!)
            lpB = launchProc("--listen-pipe \"" + pipeBA + "\" \"" + remoteChannelId + "\" " + remoteListenUin + " 3 \"" + remoteRelayUin + "\"");
            if (lpB != null) RegisterLocalGuardUid(Path.GetDirectoryName(exePath), remoteListenUin, lpB.Id);
            var lpBReady = new ManualResetEventSlim(false);
            bool lpBOk = false;
            var lpBRef = lpB;
            var tLpB = new Thread(() => {
                try {
                    string ln;
                    while ((ln = lpBRef.StandardOutput.ReadLine()) != null) {
                        if (!lpBReady.IsSet && (ln.StartsWith("READY ") || ln.StartsWith("ERR"))) {
                            if (ln.StartsWith("READY ")) {
                                lpBOk = true;
                                int lb = ln.IndexOf('[');
                                if (lb >= 0) membersInit = ln.Substring(lb).Trim();
                            } else {
                                errMsg = "listenB:" + ln;
                            }
                            lpBReady.Set();
                        } else if (ln.StartsWith("MEMBERS ") || ln.StartsWith("STATE ")) {
                            int lb = ln.IndexOf('[');
                            if (lb >= 0) {
                                string mj = ln.Substring(lb).Trim();
                                if (ln.StartsWith("STATE ")) {
                                    int rb = mj.LastIndexOf("],\"ev\"");
                                    if (rb > 0) mj = mj.Substring(0, rb + 1);
                                }
                                lock (_lk) {
                                    if (_gen == myGen) { _membersJson = mj; _lastBeatUtc = DateTime.UtcNow; }
                                }
                            }
                        } else if (ln.StartsWith("BEAT ") || ln.StartsWith("AUDIO_FLOW ")) {
                            lock (_lk) {
                                if (_gen == myGen) {
                                    _lastBeatUtc = DateTime.UtcNow;
                                    if (ln.StartsWith("AUDIO_FLOW ")) _audioFlow = ln;
                                }
                            }
                        }
                    }
                } catch {}
                finally { if (!lpBReady.IsSet) lpBReady.Set(); }
            });
            tLpB.IsBackground = true;
            tLpB.Start();

            // 4) Start Listener A (Local A -> pipeAB, EXCLUDING localRelayUin so B->A NEVER loops back!)
            lpA = launchProc("--listen-pipe \"" + pipeAB + "\" \"" + localChannelId + "\" " + localListenUin + " 3 \"" + localRelayUin + "\"");
            if (lpA != null) RegisterLocalGuardUid(Path.GetDirectoryName(exePath), localListenUin, lpA.Id);
            var lpAReady = new ManualResetEventSlim(false);
            bool lpAOk = false;
            var lpARef = lpA;
            var tLpA = new Thread(() => {
                try {
                    string ln;
                    while ((ln = lpARef.StandardOutput.ReadLine()) != null) {
                        if (!lpAReady.IsSet && (ln.StartsWith("READY ") || ln.StartsWith("ERR"))) {
                            if (ln.StartsWith("READY ")) lpAOk = true;
                            else if (string.IsNullOrEmpty(errMsg)) errMsg = "listenA:" + ln;
                            lpAReady.Set();
                        }
                    }
                } catch {}
                finally { if (!lpAReady.IsSet) lpAReady.Set(); }
            });
            tLpA.IsBackground = true;
            tLpA.Start();

            lpBReady.Wait(timeoutMs);
            lpAReady.Wait(timeoutMs);
            if (!lpBOk || lpB.HasExited) {
                errMsg = string.IsNullOrEmpty(errMsg) ? "ERR listenB_failed" : errMsg;
                throw new Exception(errMsg);
            }
            if (!lpAOk || lpA.HasExited) {
                errMsg = string.IsNullOrEmpty(errMsg) ? "ERR listenA_failed" : errMsg;
                throw new Exception(errMsg);
            }

            bool keep = false;
            lock (_lk) {
                if (_gen == myGen && !lpB.HasExited && !rpA.HasExited && !lpA.HasExited && !rpB.HasExited) {
                    _proc = lpB;
                    _relayProc = rpA;
                    _localListenProc = lpA;
                    _remoteRelayProc = rpB;
                    _twoWayOn = true;
                    _relayVol = useVol;
                    _relayChannel = localChannelId;
                    _owner = roomOwner;
                    _chan = remoteChannelId;
                    _spoof = remoteListenUin;
                    _localListenUin = localListenUin;
                    _localRelayUin = localRelayUin;
                    _remoteRelayUin = remoteRelayUin;
                    _isDe = isDe;
                    _startUtc = DateTime.UtcNow;
                    _lastBeatUtc = DateTime.UtcNow;
                    _membersJson = membersInit;
                    keep = true;
                }
            }
            if (keep) return "READY_2WAY " + roomOwner;
        } catch (Exception ex) {
            if (string.IsNullOrEmpty(errMsg)) errMsg = "ERR " + ex.Message;
        }

        foreach (var proc in new[] { lpB, rpA, lpA, rpB }) {
            if (proc == null) continue;
            try {
                if (!proc.HasExited) {
                    try { proc.StandardInput.WriteLine("STOP"); proc.StandardInput.Flush(); } catch {}
                    if (!proc.WaitForExit(300)) { try { proc.Kill(); } catch {} }
                }
                proc.Dispose();
            } catch {}
        }
        return string.IsNullOrEmpty(errMsg) ? "ERR timeout" : errMsg;
    }

    public static string ScanChannel(string exePath, string channelId, string scanUin, int scanSec, int timeoutMs) {
        var sb = new StringBuilder();
        var doneEvt = new ManualResetEventSlim(false);
        Process p = null;
        try {
            var psi = new ProcessStartInfo();
            psi.FileName = exePath;
            psi.WorkingDirectory = Path.GetDirectoryName(exePath);
            psi.Arguments = "--scan \"" + channelId + "\" " + scanUin + " " + scanSec;
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.RedirectStandardOutput = true;
            psi.RedirectStandardError = false;
            p = Process.Start(psi);
            var rdThread = new Thread(() => {
                try {
                    string ln;
                    while ((ln = p.StandardOutput.ReadLine()) != null) {
                        lock (sb) { sb.AppendLine(ln); }
                        if (ln.StartsWith("SCAN ")) { doneEvt.Set(); break; }
                    }
                } catch {}
                finally { doneEvt.Set(); }
            });
            rdThread.IsBackground = true;
            rdThread.Start();
            doneEvt.Wait(timeoutMs);
            try { if (!p.HasExited) p.Kill(); } catch {}
            doneEvt.Wait(300);
        } catch {}
        finally {
            try { if (p != null) p.Dispose(); } catch {}
        }
        lock (sb) { return sb.ToString(); }
    }

    public static string StartListener(string exePath, string channelId, string spoofUin, string roomOwner, bool isDe, int timeoutMs) {
        Stop();
        int myGen;
        lock (_lk) { myGen = _gen; }

        Process p = null;
        string firstStatus = "";
        var readyEvt = new ManualResetEventSlim(false);
        try {
            var psi = new ProcessStartInfo();
            psi.FileName = exePath;
            psi.WorkingDirectory = Path.GetDirectoryName(exePath);
            psi.Arguments = "\"" + channelId + "\" " + spoofUin + " 3";
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.RedirectStandardInput = true;
            psi.RedirectStandardOutput = true;
            psi.RedirectStandardError = false;
            p = Process.Start(psi);
            if (p != null) RegisterLocalGuardUid(Path.GetDirectoryName(exePath), spoofUin, p.Id);

            var procRef = p;
            var drainThread = new Thread(() => {
                try {
                    string ln;
                    while ((ln = procRef.StandardOutput.ReadLine()) != null) {
                        if (!readyEvt.IsSet && (ln.StartsWith("READY ") || ln.StartsWith("ERR"))) {
                            firstStatus = ln;
                            if (ln.StartsWith("READY ")) {
                                int lb = ln.IndexOf('[');
                                if (lb >= 0) {
                                    lock (_lk) {
                                        if (_gen == myGen) {
                                            _membersJson = ln.Substring(lb).Trim();
                                            _lastBeatUtc = DateTime.UtcNow;
                                        }
                                    }
                                }
                            }
                            readyEvt.Set();
                        } else if (ln.StartsWith("MEMBERS ") || ln.StartsWith("STATE ")) {
                            int lb = ln.IndexOf('[');
                            int rb = ln.LastIndexOf(']');
                            if (lb >= 0 && rb > lb) {
                                lock (_lk) {
                                    if (_gen == myGen) {
                                        _membersJson = ln.Substring(lb, rb - lb + 1).Trim();
                                        _lastBeatUtc = DateTime.UtcNow;
                                    }
                                }
                            }
                        } else if (ln.StartsWith("BEAT")) {
                            lock (_lk) {
                                if (_gen == myGen) _lastBeatUtc = DateTime.UtcNow;
                            }
                        }
                    }
                } catch {}
                finally {
                    if (!readyEvt.IsSet) readyEvt.Set();
                }
            });
            drainThread.IsBackground = true;
            drainThread.Start();

            readyEvt.Wait(timeoutMs);
            if (firstStatus != null && firstStatus.StartsWith("READY ")) {
                bool keep = false;
                lock (_lk) {
                    if (_gen == myGen && !p.HasExited) {
                        _proc = p;
                        _owner = roomOwner;
                        _chan = channelId;
                        _spoof = spoofUin;
                        _isDe = isDe;
                        _startUtc = DateTime.UtcNow;
                        _lastBeatUtc = DateTime.UtcNow;
                        int lb0 = firstStatus.IndexOf('[');
                        if (lb0 >= 0) _membersJson = firstStatus.Substring(lb0).Trim();
                        keep = true;
                    }
                }
                if (keep) return firstStatus;
            }
        } catch (Exception ex) {
            firstStatus = "ERR " + ex.Message;
        }
        try {
            if (p != null) {
                if (!p.HasExited) {
                    try { p.StandardInput.WriteLine("QUIT"); p.StandardInput.Flush(); } catch {}
                    if (!p.WaitForExit(300)) { try { p.Kill(); } catch {} }
                }
                p.Dispose();
            }
        } catch {}
        return string.IsNullOrEmpty(firstStatus) ? "ERR timeout" : firstStatus;
    }
}

public static class MwAiVoiceHub {
    [DllImport("winmm.dll")] private static extern uint timeBeginPeriod(uint uPeriod);
    [DllImport("winmm.dll")] private static extern uint timeEndPeriod(uint uPeriod);

    private const int kFrameShorts = 960;      // 10ms stereo @ 48kHz (480 frames * 2)
    private const int kFrameBytes  = 1920;     // 960 * 2 bytes
    private const int kRingCap     = 32768;    // power of 2 (~341ms stereo)
    private const int kRingMask    = kRingCap - 1;
    private const int kOutPoolCap  = 12;       // fixed pre-allocated output frame pool (120ms headroom, 0 GC allocs/sec)

    private sealed class VoiceNode {
        public string Key = "";         // "LOCAL" or remote room owner UID
        public string ChannelId = "";
        public string ListenUin = "";
        public string RelayUin = "";
        public string PipeIn = "";
        public string PipeOut = "";
        public bool HasListen = true;
        public bool HasRelay = true;
        public Process ListenProc = null;
        public Process RelayProc = null;
        public NamedPipeServerStream InServer = null;
        public NamedPipeClientStream OutClient = null;
        public DateTime StartUtc = DateTime.UtcNow;
        public volatile bool Closed = false;
        public volatile bool DropNotified = false;
        public long InBytes = 0;
        public long OutBytes = 0;

        public readonly object RingLk = new object();
        public readonly short[] Ring = new short[kRingCap];
        public int RingHead = 0;
        public int RingTail = 0;
        public int RingCount = 0;
        public bool Primed = false;
        public short LastL = 0;
        public short LastR = 0;

        public readonly short[] FrameBuf = new short[kFrameShorts];
        public readonly object OutLk = new object();
        public readonly byte[][] OutSlots = new byte[kOutPoolCap][];
        public int OutHead = 0;
        public int OutTail = 0;
        public int OutCount = 0;
        public readonly AutoResetEvent OutWake = new AutoResetEvent(false);

        public VoiceNode() {
            for (int i = 0; i < kOutPoolCap; i++) OutSlots[i] = new byte[kFrameBytes];
        }
    }

    private static readonly object _lk = new object();
    private static readonly Dictionary<string, VoiceNode> _nodes = new Dictionary<string, VoiceNode>(StringComparer.OrdinalIgnoreCase);
    private static readonly List<string> _remoteOrder = new List<string>();
    private static readonly ConcurrentQueue<string> _events = new ConcurrentQueue<string>();
    private static int _gen = 0;
    private static int _vol = 75;
    private static long _mixTicks = 0;
    private static int _mixerRunning = 0;

    private static Process LaunchVoiceProc(string exePath, string args) {
        var psi = new ProcessStartInfo();
        psi.FileName = exePath;
        psi.WorkingDirectory = Path.GetDirectoryName(exePath);
        psi.Arguments = args;
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.RedirectStandardInput = true;
        psi.RedirectStandardOutput = true;
        psi.RedirectStandardError = false;
        return Process.Start(psi);
    }

    private static void StopProcSafe(Process p) {
        if (p == null) return;
        try {
            if (!p.HasExited) {
                try { p.StandardInput.WriteLine("STOP"); p.StandardInput.Flush(); } catch {}
                if (!p.WaitForExit(450)) { try { p.Kill(); } catch {} }
            }
        } catch {}
        try { p.Dispose(); } catch {}
    }

    private static void DisposeNode(VoiceNode n) {
        if (n == null) return;
        n.Closed = true;
        try { n.OutWake.Set(); } catch {}
        try { if (n.InServer != null) n.InServer.Dispose(); } catch {}
        try { if (n.OutClient != null) n.OutClient.Dispose(); } catch {}
        n.InServer = null;
        n.OutClient = null;
        StopProcSafe(n.ListenProc);
        StopProcSafe(n.RelayProc);
        n.ListenProc = null;
        n.RelayProc = null;
        try { n.OutWake.Dispose(); } catch {}
    }

    private static void PushSamples(VoiceNode n, byte[] raw, int byteCount) {
        int samples = byteCount / 2;
        if (samples <= 0) return;
        lock (n.RingLk) {
            // Keep latency tight while absorbing scheduling bursts: if backlog > 150ms (14400 shorts), crossfade-trim to 50ms (4800 shorts)
            if (n.RingCount > 14400) {
                int drop = (n.RingCount - 4800) & ~1;
                const int xf = 16;
                short[] oldL = new short[xf];
                short[] oldR = new short[xf];
                for (int f = 0; f < xf; f++) {
                    oldL[f] = n.Ring[(n.RingHead + f * 2) & kRingMask];
                    oldR[f] = n.Ring[(n.RingHead + f * 2 + 1) & kRingMask];
                }
                n.RingHead = (n.RingHead + drop) & kRingMask;
                n.RingCount -= drop;
                for (int f = 0; f < xf; f++) {
                    int num = f + 1;
                    int den = xf + 1;
                    int iL = (n.RingHead + f * 2) & kRingMask;
                    int iR = (n.RingHead + f * 2 + 1) & kRingMask;
                    n.Ring[iL] = (short)((oldL[f] * (den - num) + n.Ring[iL] * num) / den);
                    n.Ring[iR] = (short)((oldR[f] * (den - num) + n.Ring[iR] * num) / den);
                }
            }
            for (int i = 0; i < samples; i++) {
                if (n.RingCount >= kRingCap) {
                    n.RingHead = (n.RingHead + 2) & kRingMask;
                    n.RingCount -= 2;
                }
                int bi = i * 2;
                short s = (short)(raw[bi] | (raw[bi + 1] << 8));
                n.Ring[n.RingTail] = s;
                n.RingTail = (n.RingTail + 1) & kRingMask;
                n.RingCount++;
            }
        }
    }

    private static bool PopFrame(VoiceNode n, short[] dst) {
        lock (n.RingLk) {
            // Prime 30ms (2880 shorts) before emitting so 1-5ms Windows scheduler jitter never causes constant chop/underrun
            if (!n.Primed) {
                if (n.RingCount < 2880) {
                    Array.Clear(dst, 0, kFrameShorts);
                    return false;
                }
                n.Primed = true;
            }
            if (n.RingCount >= kFrameShorts) {
                int peak = 0;
                for (int i = 0; i < kFrameShorts; i++) {
                    short v = n.Ring[n.RingHead];
                    dst[i] = v;
                    int av = v < 0 ? -v : v;
                    if (av > peak) peak = av;
                    n.RingHead = (n.RingHead + 1) & kRingMask;
                }
                n.RingCount -= kFrameShorts;
                n.LastL = dst[kFrameShorts - 2];
                n.LastR = dst[kFrameShorts - 1];
                return peak > 0;
            }
            int avail = n.RingCount & ~1;
            int pk2 = 0;
            for (int i = 0; i < avail; i++) {
                short v = n.Ring[n.RingHead];
                dst[i] = v;
                int av = v < 0 ? -v : v;
                if (av > pk2) pk2 = av;
                n.RingHead = (n.RingHead + 1) & kRingMask;
            }
            n.RingCount -= avail;
            short fL = avail >= 2 ? dst[avail - 2] : n.LastL;
            short fR = avail >= 2 ? dst[avail - 1] : n.LastR;
            // Smooth 16-frame fade-out on underrun (eliminates pops/clicks)
            int remFrames = (kFrameShorts - avail) / 2;
            int fadeFrames = Math.Min(remFrames, 16);
            if (fadeFrames > 0 && (fL != 0 || fR != 0)) {
                for (int f = 0; f < fadeFrames; f++) {
                    int idx = avail + f * 2;
                    int num = fadeFrames - 1 - f;
                    dst[idx]     = (short)((fL * num) / fadeFrames);
                    dst[idx + 1] = (short)((fR * num) / fadeFrames);
                }
                pk2 = Math.Max(pk2, Math.Max(Math.Abs((int)fL), Math.Abs((int)fR)));
                int zStart = avail + fadeFrames * 2;
                for (int i = zStart; i < kFrameShorts; i++) dst[i] = 0;
            } else {
                for (int i = avail; i < kFrameShorts; i++) dst[i] = 0;
            }
            n.LastL = 0;
            n.LastR = 0;
            n.Primed = false;
            return pk2 > 0;
        }
    }

    private static void EnsureMixerThread() {
        if (Interlocked.CompareExchange(ref _mixerRunning, 1, 0) != 0) return;
        var t = new Thread(() => {
            var sw = Stopwatch.StartNew();
            double ticksPer10Ms = Stopwatch.Frequency * 0.010;
            double nextTick = ticksPer10Ms;
            int[] total = new int[kFrameShorts];
            bool[] activeMask = new bool[8];
            bool hiResTimer = false;
            try {
                while (true) {
                    List<VoiceNode> snap;
                    lock (_lk) {
                        snap = new List<VoiceNode>(_nodes.Values.Count);
                        foreach (var v in _nodes.Values) {
                            if (v != null && !v.Closed) snap.Add(v);
                        }
                    }
                    if (snap.Count == 0) {
                        if (hiResTimer) { try { timeEndPeriod(1); } catch {} hiResTimer = false; }
                        Thread.Sleep(50);
                        nextTick = sw.ElapsedTicks + ticksPer10Ms;
                        continue;
                    }
                    if (!hiResTimer) {
                        try { if (timeBeginPeriod(1) == 0) hiResTimer = true; } catch {}
                    }
                    long nowTick = sw.ElapsedTicks;
                    if (nowTick < nextTick) {
                        double remMs = (nextTick - nowTick) * 1000.0 / Stopwatch.Frequency;
                        if (remMs >= 2.0) Thread.Sleep((int)remMs - 1);
                        while (sw.ElapsedTicks < nextTick) Thread.SpinWait(64);
                    }
                    nextTick += ticksPer10Ms;
                    if ((sw.ElapsedTicks - nextTick) > (ticksPer10Ms * 6.0)) nextTick = sw.ElapsedTicks + ticksPer10Ms;

                    Array.Clear(total, 0, kFrameShorts);
                    int activeCnt = 0;
                    if (activeMask.Length < snap.Count) activeMask = new bool[snap.Count];
                    for (int ni = 0; ni < snap.Count; ni++) {
                        bool hasSig = snap[ni].HasListen ? PopFrame(snap[ni], snap[ni].FrameBuf) : false;
                        activeMask[ni] = hasSig;
                        if (hasSig) {
                            activeCnt++;
                            short[] fb = snap[ni].FrameBuf;
                            for (int k = 0; k < kFrameShorts; k++) total[k] += fb[k];
                        }
                    }
                    if (snap.Count < 2) continue;

                    // N-1 Mix-Minus Matrix: every node with HasRelay receives sum(j != i) into pre-allocated ring slots (0 GC)
                    for (int ni = 0; ni < snap.Count; ni++) {
                        var node = snap[ni];
                        if (!node.HasRelay) continue;
                        bool othersSilent = (activeCnt == 0) || (activeCnt == 1 && activeMask[ni]);
                        lock (node.OutLk) {
                            if (node.OutCount >= 8) {
                                // Drop oldest queued frame to cap outbound latency <= 80ms while absorbing GC pauses
                                node.OutHead = (node.OutHead + 1) % kOutPoolCap;
                                node.OutCount--;
                            }
                            byte[] outBytes = node.OutSlots[node.OutTail];
                            if (othersSilent) {
                                Array.Clear(outBytes, 0, kFrameBytes);
                            } else {
                                short[] fb = node.FrameBuf;
                                bool subOwn = activeMask[ni];
                                for (int k = 0; k < kFrameShorts; k++) {
                                    int m = subOwn ? (total[k] - fb[k]) : total[k];
                                    if (m > 28000) m = 28000 + (int)(4500.0 * Math.Tanh((m - 28000) / 4500.0));
                                    else if (m < -28000) m = -28000 - (int)(4500.0 * Math.Tanh((-m - 28000) / 4500.0));
                                    if (m > 32767) m = 32767;
                                    else if (m < -32768) m = -32768;
                                    int bi = k * 2;
                                    outBytes[bi]     = (byte)(m & 0xFF);
                                    outBytes[bi + 1] = (byte)((m >> 8) & 0xFF);
                                }
                            }
                            node.OutTail = (node.OutTail + 1) % kOutPoolCap;
                            node.OutCount++;
                        }
                        try { node.OutWake.Set(); } catch {}
                    }
                    Interlocked.Increment(ref _mixTicks);
                }
            } finally {
                if (hiResTimer) { try { timeEndPeriod(1); } catch {} }
            }
        });
        t.IsBackground = true;
        t.Priority = ThreadPriority.AboveNormal;
        t.Start();
    }

    private static bool IsNodeAlive(VoiceNode n) {
        if (n == null || n.Closed) return false;
        if (n.HasListen && (n.ListenProc == null || n.ListenProc.HasExited)) return false;
        if (n.HasRelay && (n.RelayProc == null || n.RelayProc.HasExited)) return false;
        return (n.HasListen || n.HasRelay);
    }

    private static string StartNodeCore(string exePath, string key, string channelId, string listenUin, string relayUin, int vol, bool writeGuardWhitelist, int timeoutMs, bool enableListen, bool enableRelay) {
        int id = Interlocked.Increment(ref _gen);
        int pid = Process.GetCurrentProcess().Id;
        var n = new VoiceNode();
        n.Key = key;
        n.ChannelId = channelId;
        n.ListenUin = listenUin;
        n.RelayUin = relayUin;
        n.HasListen = enableListen;
        n.HasRelay = enableRelay;
        n.PipeIn  = "mw_vhub_in_" + pid + "_" + id;
        n.PipeOut = "mw_vhub_out_" + pid + "_" + id;

        string errMsg = "";
        try {
            int useVol = Math.Max(0, Math.Min(200, vol));

            // 1) Create inbound pipe server BEFORE launching --listen-pipe (only if enableListen)
            if (enableListen) {
                n.InServer = new NamedPipeServerStream(n.PipeIn, PipeDirection.In, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous, 65536, 0);
                var inThread = new Thread(() => {
                    try {
                        var ar = n.InServer.BeginWaitForConnection(null, null);
                        while (!n.Closed && !ar.AsyncWaitHandle.WaitOne(200)) {}
                        if (n.Closed) return;
                        n.InServer.EndWaitForConnection(ar);
                        byte[] buf = new byte[3844];
                        int carry = 0;
                        while (!n.Closed && n.InServer.IsConnected) {
                            int got = n.InServer.Read(buf, carry, 3840);
                            if (got <= 0) break;
                            int totalB = carry + got;
                            int aligned = totalB & ~3; // 4-byte stereo frame aligned
                            if (aligned > 0) {
                                PushSamples(n, buf, aligned);
                                Interlocked.Add(ref n.InBytes, aligned);
                            }
                            carry = totalB - aligned;
                            for (int c = 0; c < carry; c++) buf[c] = buf[aligned + c];
                        }
                    } catch {}
                });
                inThread.IsBackground = true;
                inThread.Start();
            }

            // 2) Launch --relay-pipe (only if enableRelay)
            ManualResetEventSlim rpReady = null;
            bool rpOk = !enableRelay;
            if (enableRelay) {
                n.RelayProc = LaunchVoiceProc(exePath, "--relay-pipe \"" + n.PipeOut + "\" \"" + channelId + "\" " + relayUin + " " + useVol);
                if (writeGuardWhitelist) {
                    MwAiVoiceRunner.RegisterLocalGuardUid(Path.GetDirectoryName(exePath), relayUin, n.RelayProc.Id);
                }
                rpReady = new ManualResetEventSlim(false);
                var rpRef = n.RelayProc;
                var tRp = new Thread(() => {
                    string rpLastErr = "";
                    try {
                        string ln;
                        while ((ln = rpRef.StandardOutput.ReadLine()) != null) {
                            if (!rpReady.IsSet && (ln.StartsWith("RELAY_READY ") || ln.StartsWith("ERR"))) {
                                if (ln.StartsWith("RELAY_READY ")) rpOk = true;
                                else errMsg = "relay:" + ln;
                                rpReady.Set();
                            } else if (rpOk && (ln.StartsWith("ERR") || ln.StartsWith("KICKED") || ln.StartsWith("DISCONNECTED"))) {
                                rpLastErr = ln;
                            }
                        }
                    } catch {}
                    finally {
                        if (!rpReady.IsSet) rpReady.Set();
                        if (rpOk && !n.Closed && !n.DropNotified) {
                            n.DropNotified = true;
                            _events.Enqueue(key + "\trelay\t" + (string.IsNullOrEmpty(rpLastErr) ? "exited" : rpLastErr));
                        }
                    }
                });
                tRp.IsBackground = true;
                tRp.Start();
            }

            // 3) Launch --listen-pipe (only if enableListen; excludes own relayUin when 2-way -> 0% self-loop!)
            ManualResetEventSlim lpReady = null;
            bool lpOk = !enableListen;
            if (enableListen) {
                string exPart = (enableRelay && !string.IsNullOrEmpty(relayUin)) ? (" \"" + relayUin + "\"") : "";
                n.ListenProc = LaunchVoiceProc(exePath, "--listen-pipe \"" + n.PipeIn + "\" \"" + channelId + "\" " + listenUin + " 3" + exPart);
                if (writeGuardWhitelist) {
                    MwAiVoiceRunner.RegisterLocalGuardUid(Path.GetDirectoryName(exePath), listenUin, n.ListenProc.Id);
                }
                lpReady = new ManualResetEventSlim(false);
                var lpRef = n.ListenProc;
                var tLp = new Thread(() => {
                    string lpLastErr = "";
                    try {
                        string ln;
                        while ((ln = lpRef.StandardOutput.ReadLine()) != null) {
                            if (!lpReady.IsSet && (ln.StartsWith("READY ") || ln.StartsWith("ERR"))) {
                                if (ln.StartsWith("READY ")) lpOk = true;
                                else if (string.IsNullOrEmpty(errMsg)) errMsg = "listen:" + ln;
                                lpReady.Set();
                            } else if (lpOk && (ln.StartsWith("ERR") || ln.StartsWith("KICKED") || ln.StartsWith("DISCONNECTED"))) {
                                lpLastErr = ln;
                            }
                        }
                    } catch {}
                    finally {
                        if (!lpReady.IsSet) lpReady.Set();
                        if (lpOk && !n.Closed && !n.DropNotified) {
                            n.DropNotified = true;
                            _events.Enqueue(key + "\tlisten\t" + (string.IsNullOrEmpty(lpLastErr) ? "exited" : lpLastErr));
                        }
                    }
                });
                tLp.IsBackground = true;
                tLp.Start();
            }

            if (rpReady != null) rpReady.Wait(5500);
            if (lpReady != null) lpReady.Wait(timeoutMs);
            if (enableRelay && (!rpOk || n.RelayProc.HasExited)) {
                errMsg = string.IsNullOrEmpty(errMsg) ? "ERR relay_failed" : errMsg;
                throw new Exception(errMsg);
            }
            if (enableListen && (!lpOk || n.ListenProc.HasExited)) {
                errMsg = string.IsNullOrEmpty(errMsg) ? "ERR listen_failed" : errMsg;
                throw new Exception(errMsg);
            }

            // 4) Start dedicated non-blocking PipeOut writer thread connecting to --relay-pipe (only if enableRelay)
            if (enableRelay) {
                var outThread = new Thread(() => {
                    byte[] txCopy = new byte[kFrameBytes];
                    while (!n.Closed) {
                        if (n.OutClient == null || !n.OutClient.IsConnected) {
                            try {
                                try { if (n.OutClient != null) n.OutClient.Dispose(); } catch {}
                                n.OutClient = new NamedPipeClientStream(".", n.PipeOut, PipeDirection.Out);
                                n.OutClient.Connect(1500);
                            } catch {
                                Thread.Sleep(150);
                                continue;
                            }
                        }
                        n.OutWake.WaitOne(100);
                        while (!n.Closed) {
                            bool gotFrame = false;
                            lock (n.OutLk) {
                                if (n.OutCount > 0) {
                                    Buffer.BlockCopy(n.OutSlots[n.OutHead], 0, txCopy, 0, kFrameBytes);
                                    n.OutHead = (n.OutHead + 1) % kOutPoolCap;
                                    n.OutCount--;
                                    gotFrame = true;
                                }
                            }
                            if (!gotFrame) break;
                            try {
                                n.OutClient.Write(txCopy, 0, kFrameBytes);
                                Interlocked.Add(ref n.OutBytes, kFrameBytes);
                            } catch {
                                try { n.OutClient.Dispose(); } catch {}
                                n.OutClient = null;
                                break;
                            }
                        }
                    }
                });
                outThread.IsBackground = true;
                outThread.Priority = ThreadPriority.AboveNormal;
                outThread.Start();
            }

            VoiceNode oldSame = null;
            lock (_lk) {
                _vol = useVol;
                if (_nodes.TryGetValue(key, out oldSame)) {
                    _nodes[key] = n;
                } else {
                    _nodes[key] = n;
                    if (!string.Equals(key, "LOCAL", StringComparison.OrdinalIgnoreCase)) _remoteOrder.Add(key);
                }
            }
            if (oldSame != null && oldSame != n) DisposeNode(oldSame);
            EnsureMixerThread();
            return "READY " + key;
        } catch (Exception ex) {
            if (string.IsNullOrEmpty(errMsg)) errMsg = "ERR " + ex.Message;
        }
        DisposeNode(n);
        return errMsg;
    }

    public static bool IsActive() {
        lock (_lk) {
            bool hasLocal = false;
            int remAlive = 0;
            foreach (var kv in _nodes) {
                if (!IsNodeAlive(kv.Value)) continue;
                if (string.Equals(kv.Key, "LOCAL", StringComparison.OrdinalIgnoreCase)) hasLocal = true;
                else remAlive++;
            }
            return hasLocal && remAlive >= 1;
        }
    }

    public static bool IsListenOnly() {
        lock (_lk) {
            VoiceNode loc;
            if (_nodes.TryGetValue("LOCAL", out loc) && IsNodeAlive(loc)) {
                return !loc.HasListen && loc.HasRelay;
            }
            return false;
        }
    }

    public static bool IsSpeakOnly() {
        lock (_lk) {
            VoiceNode loc;
            if (_nodes.TryGetValue("LOCAL", out loc) && IsNodeAlive(loc)) {
                return loc.HasListen && !loc.HasRelay;
            }
            return false;
        }
    }

    public static int CountRemoteAlive() {
        lock (_lk) {
            int rem = 0;
            foreach (var kv in _nodes) {
                if (string.Equals(kv.Key, "LOCAL", StringComparison.OrdinalIgnoreCase)) continue;
                if (IsNodeAlive(kv.Value)) rem++;
            }
            return rem;
        }
    }

    public static string[] GetRemoteOwners() {
        lock (_lk) {
            var res = new List<string>();
            foreach (var k in _remoteOrder) {
                VoiceNode n;
                if (_nodes.TryGetValue(k, out n) && IsNodeAlive(n)) {
                    res.Add(k);
                }
            }
            return res.ToArray();
        }
    }

    public static string EnsureLocal(string exePath, string localChannelId, string localListenUin, string localRelayUin, int vol, int timeoutMs) {
        return EnsureLocal(exePath, localChannelId, localListenUin, localRelayUin, vol, timeoutMs, true, true);
    }

    public static string EnsureLocal(string exePath, string localChannelId, string localListenUin, string localRelayUin, int vol, int timeoutMs, bool enableListen) {
        return EnsureLocal(exePath, localChannelId, localListenUin, localRelayUin, vol, timeoutMs, enableListen, true);
    }

    public static string EnsureLocal(string exePath, string localChannelId, string localListenUin, string localRelayUin, int vol, int timeoutMs, bool enableListen, bool enableRelay) {
        lock (_lk) {
            VoiceNode loc;
            if (_nodes.TryGetValue("LOCAL", out loc) && IsNodeAlive(loc) &&
                loc.HasListen == enableListen && loc.HasRelay == enableRelay &&
                string.Equals(loc.ChannelId, localChannelId, StringComparison.OrdinalIgnoreCase)) {
                return "REUSED LOCAL";
            }
        }
        return StartNodeCore(exePath, "LOCAL", localChannelId, localListenUin, localRelayUin, vol, enableRelay, timeoutMs, enableListen, enableRelay);
    }

    public static string AddRemoteRoom(string exePath, string roomOwner, string remoteChannelId, string remoteListenUin, string remoteRelayUin, int vol, int timeoutMs) {
        return AddRemoteRoom(exePath, roomOwner, remoteChannelId, remoteListenUin, remoteRelayUin, vol, timeoutMs, true, true);
    }

    public static string AddRemoteRoom(string exePath, string roomOwner, string remoteChannelId, string remoteListenUin, string remoteRelayUin, int vol, int timeoutMs, bool enableRelay) {
        return AddRemoteRoom(exePath, roomOwner, remoteChannelId, remoteListenUin, remoteRelayUin, vol, timeoutMs, true, enableRelay);
    }

    public static string AddRemoteRoom(string exePath, string roomOwner, string remoteChannelId, string remoteListenUin, string remoteRelayUin, int vol, int timeoutMs, bool enableListen, bool enableRelay) {
        lock (_lk) {
            VoiceNode ex;
            if (_nodes.TryGetValue(roomOwner, out ex) && IsNodeAlive(ex) &&
                ex.HasListen == enableListen && ex.HasRelay == enableRelay &&
                string.Equals(ex.ChannelId, remoteChannelId, StringComparison.OrdinalIgnoreCase)) {
                return "REUSED " + roomOwner;
            }
            // Max 4 remote rooms (+ LOCAL = 5 rooms)
            int aliveRem = 0;
            foreach (var kv in _nodes) {
                if (string.Equals(kv.Key, "LOCAL", StringComparison.OrdinalIgnoreCase)) continue;
                if (IsNodeAlive(kv.Value) && !string.Equals(kv.Key, roomOwner, StringComparison.OrdinalIgnoreCase)) aliveRem++;
            }
            if (aliveRem >= 4) return "ERR max_4_remote_rooms";
        }
        return StartNodeCore(exePath, roomOwner, remoteChannelId, remoteListenUin, remoteRelayUin, vol, false, timeoutMs, enableListen, enableRelay);
    }

    public static bool RemoveRemoteRoom(string roomOwner) {
        VoiceNode target = null;
        int remLeft = 0;
        VoiceNode locToClose = null;
        lock (_lk) {
            if (_nodes.TryGetValue(roomOwner, out target)) {
                _nodes.Remove(roomOwner);
                _remoteOrder.RemoveAll(x => string.Equals(x, roomOwner, StringComparison.OrdinalIgnoreCase));
            }
            foreach (var kv in _nodes) {
                if (!string.Equals(kv.Key, "LOCAL", StringComparison.OrdinalIgnoreCase) && kv.Value != null && !kv.Value.Closed) remLeft++;
            }
            if (remLeft == 0 && _nodes.TryGetValue("LOCAL", out locToClose)) {
                _nodes.Remove("LOCAL");
            }
        }
        if (target != null) DisposeNode(target);
        if (locToClose != null) DisposeNode(locToClose);
        return target != null;
    }

    public static string[] DrainEvents() {
        var list = new List<string>();
        string item;
        while (_events.TryDequeue(out item)) list.Add(item);
        return list.ToArray();
    }

    public static int StopAll() {
        List<VoiceNode> all;
        lock (_lk) {
            all = new List<VoiceNode>(_nodes.Values);
            _nodes.Clear();
            _remoteOrder.Clear();
        }
        foreach (var n in all) DisposeNode(n);
        string dump;
        while (_events.TryDequeue(out dump)) {}
        return all.Count;
    }

    public static bool SetVolAll(int vol) {
        int v = Math.Max(0, Math.Min(200, vol));
        List<VoiceNode> snap;
        lock (_lk) {
            _vol = v;
            snap = new List<VoiceNode>(_nodes.Values);
        }
        bool any = false;
        foreach (var n in snap) {
            if (n == null || n.Closed || n.RelayProc == null) continue;
            try {
                if (!n.RelayProc.HasExited) {
                    n.RelayProc.StandardInput.WriteLine("VOL " + v);
                    n.RelayProc.StandardInput.Flush();
                    any = true;
                }
            } catch {}
        }
        return any;
    }

    public static int GetVol() { lock (_lk) { return _vol; } }
    public static long GetMixTicks() { return Interlocked.Read(ref _mixTicks); }
    public static string GetLocalChannelId() {
        lock (_lk) {
            VoiceNode loc;
            if (_nodes.TryGetValue("LOCAL", out loc) && IsNodeAlive(loc)) {
                return loc.ChannelId ?? "";
            }
            return "";
        }
    }

    public static string GetStatusSummary() {
        lock (_lk) {
            var parts = new List<string>();
            foreach (var k in _remoteOrder) {
                VoiceNode n;
                if (!_nodes.TryGetValue(k, out n) || n == null || n.Closed) continue;
                bool al = IsNodeAlive(n);
                int up = (int)Math.Max(0, (DateTime.UtcNow - n.StartUtc).TotalSeconds);
                parts.Add(k + ":" + (al ? "1" : "0") + ":" + up + ":" + (Interlocked.Read(ref n.InBytes) / 1024) + ":" + (Interlocked.Read(ref n.OutBytes) / 1024));
            }
            return string.Join("|", parts.ToArray());
        }
    }
}
'@
}

if (-not ("MwAiLiveHud" -as [type])) {
    Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -Language CSharp -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

public static class MwAiLiveHud {
    [StructLayout(LayoutKind.Sequential)]
    private struct RECT { public int Left, Top, Right, Bottom; }

    [DllImport("user32.dll")]
    private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")]
    private static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")]
    private static extern bool IsWindow(IntPtr hWnd);
    [DllImport("user32.dll")]
    private static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);

    private static readonly IntPtr HWND_TOPMOST = new IntPtr(-1);
    private const uint SWP_NOACTIVATE = 0x0010;
    private const uint SWP_SHOWWINDOW = 0x0040;
    private const uint SWP_HIDEWINDOW = 0x0080;

    private class HudLine {
        public string Text;
        public Color Color;
        public bool Bold;
    }

    private class HudForm : Form {
        private List<HudLine> _lines = new List<HudLine>();
        private readonly object _drawLk = new object();

        public HudForm() {
            this.FormBorderStyle = FormBorderStyle.None;
            this.ShowInTaskbar = false;
            this.TopMost = true;
            this.StartPosition = FormStartPosition.Manual;
            this.BackColor = Color.FromArgb(18, 21, 28);
            this.Opacity = 0.88;
            this.DoubleBuffered = true;
            this.Width = 430;
            this.Height = 180;
        }

        protected override bool ShowWithoutActivation { get { return true; } }

        protected override CreateParams CreateParams {
            get {
                CreateParams cp = base.CreateParams;
                // WS_EX_LAYERED (0x80000) | WS_EX_TRANSPARENT (0x20, click-through) | WS_EX_TOOLWINDOW (0x80) | WS_EX_NOACTIVATE (0x08000000) | WS_EX_TOPMOST (0x8)
                cp.ExStyle |= 0x080800A8;
                return cp;
            }
        }

        public void SetLines(List<HudLine> nextLines) {
            int newH = 22 + Math.Max(1, nextLines.Count) * 19 + 10;
            if (newH < 80) newH = 80;
            if (newH > 460) newH = 460;
            lock (_drawLk) { _lines = nextLines; }
            if (this.Height != newH) this.Height = newH;
            this.Invalidate();
        }

        protected override void OnPaint(PaintEventArgs e) {
            base.OnPaint(e);
            Graphics g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;

            // Dark Discord-style card with thin cyan border
            using (var bg = new SolidBrush(Color.FromArgb(20, 23, 31))) {
                g.FillRectangle(bg, 0, 0, this.Width, this.Height);
            }
            using (var pen = new Pen(Color.FromArgb(0, 200, 235), 1.5f)) {
                g.DrawRectangle(pen, 1, 1, this.Width - 3, this.Height - 3);
            }
            using (var bar = new SolidBrush(Color.FromArgb(0, 210, 245))) {
                g.FillRectangle(bar, 1, 1, 4, this.Height - 2);
            }

            List<HudLine> snap;
            lock (_drawLk) { snap = new List<HudLine>(_lines); }

            using (var fReg = new Font("Segoe UI", 9.0f, FontStyle.Regular))
            using (var fBold = new Font("Segoe UI", 9.0f, FontStyle.Bold)) {
                int y = 10;
                foreach (var ln in snap) {
                    using (var br = new SolidBrush(ln.Color)) {
                        var rect = new RectangleF(12, y, this.Width - 20, 20);
                        var sf = new StringFormat { Trimming = StringTrimming.EllipsisCharacter, FormatFlags = StringFormatFlags.NoWrap };
                        g.DrawString(ln.Text, ln.Bold ? fBold : fReg, br, rect, sf);
                    }
                    y += 19;
                    if (y > this.Height - 14) break;
                }
            }
        }
    }

    private static readonly object _lk = new object();
    private static Thread _uiThread = null;
    private static HudForm _form = null;
    private static volatile bool _wantVisible = false;
    private static List<HudLine> _pendingLines = new List<HudLine>();
    private static volatile bool _dirty = false;

    private static void EnsureStarted() {
        lock (_lk) {
            if (_uiThread != null && _uiThread.IsAlive) return;
            var ready = new ManualResetEventSlim(false);
            _uiThread = new Thread(() => {
                try {
                    Application.EnableVisualStyles();
                    var f = new HudForm();
                    var timer = new System.Windows.Forms.Timer();
                    timer.Interval = 500;
                    IntPtr cachedGameHwnd = IntPtr.Zero;
                    int lastLookupTick = 0;
                    int lastX = int.MinValue, lastY = int.MinValue, lastW = -1, lastH = -1;
                    bool lastShown = false;
                    timer.Tick += (s, e) => {
                        try {
                            if (!_wantVisible) {
                                if (f.Visible || lastShown) {
                                    SetWindowPos(f.Handle, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOACTIVATE | SWP_HIDEWINDOW);
                                    f.Visible = false;
                                    lastShown = false;
                                }
                                return;
                            }
                            if (_dirty) {
                                List<HudLine> copy;
                                lock (_lk) {
                                    copy = new List<HudLine>(_pendingLines);
                                    _dirty = false;
                                }
                                f.SetLines(copy);
                            }
                            // Cache MiniGameApp HWND instead of calling Process.GetProcessesByName every tick
                            int nowTick = Environment.TickCount;
                            if (cachedGameHwnd == IntPtr.Zero || !IsWindow(cachedGameHwnd) || (nowTick - lastLookupTick) > 3000) {
                                lastLookupTick = nowTick;
                                cachedGameHwnd = IntPtr.Zero;
                                var procs = Process.GetProcessesByName("MiniGameApp");
                                if (procs != null) {
                                    if (procs.Length > 0) cachedGameHwnd = procs[0].MainWindowHandle;
                                    foreach (var pr in procs) { try { pr.Dispose(); } catch {} }
                                }
                            }
                            int x = Screen.PrimaryScreen.WorkingArea.Right - f.Width - 14;
                            int y = Screen.PrimaryScreen.WorkingArea.Top + 48;
                            bool gameMinimized = false;
                            if (cachedGameHwnd != IntPtr.Zero) {
                                if (IsIconic(cachedGameHwnd)) {
                                    gameMinimized = true;
                                } else {
                                    RECT r;
                                    if (GetWindowRect(cachedGameHwnd, out r) && (r.Right - r.Left) > 300 && (r.Bottom - r.Top) > 200) {
                                        x = r.Right - f.Width - 14;
                                        y = r.Top + 46;
                                    }
                                }
                            }
                            if (gameMinimized) {
                                if (f.Visible || lastShown) {
                                    SetWindowPos(f.Handle, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOACTIVATE | SWP_HIDEWINDOW);
                                    f.Visible = false;
                                    lastShown = false;
                                }
                                return;
                            }
                            if (!f.Visible) f.Visible = true;
                            if (!lastShown || x != lastX || y != lastY || f.Width != lastW || f.Height != lastH) {
                                SetWindowPos(f.Handle, HWND_TOPMOST, x, y, f.Width, f.Height, SWP_NOACTIVATE | SWP_SHOWWINDOW);
                                lastX = x; lastY = y; lastW = f.Width; lastH = f.Height; lastShown = true;
                            }
                        } catch {}
                    };
                    timer.Start();
                    _form = f;
                    ready.Set();
                    Application.Run();
                } catch {
                    ready.Set();
                }
            });
            _uiThread.SetApartmentState(ApartmentState.STA);
            _uiThread.IsBackground = true;
            _uiThread.Start();
            ready.Wait(3000);
        }
    }

    public static void Update(string[] taggedLines) {
        EnsureStarted();
        var next = new List<HudLine>();
        if (taggedLines != null) {
            foreach (var raw in taggedLines) {
                if (string.IsNullOrEmpty(raw)) continue;
                Color col = Color.FromArgb(232, 236, 244);
                bool bold = false;
                string txt = raw;
                if (txt.StartsWith("HDR|")) { col = Color.FromArgb(0, 229, 255); bold = true; txt = txt.Substring(4); }
                else if (txt.StartsWith("OK|")) { col = Color.FromArgb(87, 242, 135); bold = true; txt = txt.Substring(3); }
                else if (txt.StartsWith("WARN|")) { col = Color.FromArgb(254, 231, 92); txt = txt.Substring(5); }
                else if (txt.StartsWith("ERR|")) { col = Color.FromArgb(255, 107, 107); bold = true; txt = txt.Substring(4); }
                else if (txt.StartsWith("CHAT|")) { col = Color.FromArgb(215, 230, 255); txt = txt.Substring(5); }
                else if (txt.StartsWith("DIM|")) { col = Color.FromArgb(155, 165, 180); txt = txt.Substring(4); }
                next.Add(new HudLine { Text = txt, Color = col, Bold = bold });
            }
        }
        lock (_lk) {
            _pendingLines = next;
            _dirty = true;
            _wantVisible = (next.Count > 0);
        }
    }

    public static void Hide() {
        lock (_lk) {
            _wantVisible = false;
            _pendingLines = new List<HudLine>();
            _dirty = true;
        }
    }

    public static bool IsVisible() {
        return _wantVisible && _form != null;
    }
}
'@
}

function Set-AutoNoimicWhitelist([string]$uid = "") {
    try {
        $wlPath = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_antibotmic_whitelist.txt" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_antibotmic_whitelist.txt" }
        $lines = New-Object System.Collections.Generic.List[string]
        if (Test-Path $wlPath) {
            foreach ($ln in (Get-Content -Path $wlPath -Encoding UTF8 -ErrorAction SilentlyContinue)) {
                if ($ln -notmatch '#\s*auto-noimic\s*$') { $lines.Add([string]$ln) }
            }
        }
        $added = New-Object System.Collections.Generic.HashSet[string]
        foreach ($tok in ($uid -split '[,\s;]+')) {
            $tu = $tok.Trim()
            if ($tu -match '^\d{5,12}$' -and $added.Add($tu)) {
                $lines.Add("$tu # auto-noimic")
            }
        }
        $enc = New-Object System.Text.UTF8Encoding($false)
        [IO.File]::WriteAllText($wlPath, (($lines.ToArray() -join "`r`n") + "`r`n"), $enc)
    } catch {}
}

function Stop-AiBotmic {
    $vStopped = [MwAiVoiceRunner]::Stop()
    $hStopped = ([MwAiVoiceHub]::StopAll() -gt 0)
    Set-AutoNoimicWhitelist ""
    if ($script:AiChatPairedWithMic -and [MwAiChatWatchRunner]::IsAlive()) {
        $null = Stop-AiBotchat
    }
    $changed = $false
    if ($script:AiActiveWatch -and $script:AiActiveWatch.mode -eq "botmic") {
        $script:AiActiveWatch = $null
        $changed = $true
    }
    if ($script:AiActiveMicBridge) {
        $script:AiActiveMicBridge = $null
        $changed = $true
    }
    if ($changed) { Save-AiRoles }
    Update-AiLiveHudOverlay $true
    return ($vStopped -or $hStopped)
}

function Select-SafeYouMeListenerUid([string]$exePath, [string]$channelId, [string]$roomOwner, [string[]]$roomPlayers, [string]$preferUid = "", [string[]]$excludeUins = @()) {
    $selfA = Normalize-MwUid $OwnerUin
    $selfB = Normalize-MwUid $script:LocalClientUin
    $exSet = New-Object System.Collections.Generic.HashSet[string]
    foreach ($eu in @($excludeUins)) {
        $neu = Normalize-MwUid ([string]$eu)
        if ($neu) { $null = $exSet.Add($neu) }
    }
    $voiceMap = @{}
    $rndScan = Get-MwSignedVoiceUin $channelId "ai_scan" (Get-Random -Minimum 0 -Maximum 8)
    $scanOut = [MwAiVoiceRunner]::ScanChannel($exePath, $channelId, $rndScan, 2, 8000)
    if ($scanOut) {
        foreach ($lineS in ($scanOut -split "`r?`n")) {
            if ($lineS -match '^SCAN\s+(\[.*\])$') {
                try {
                    $sArr = $Matches[1] | ConvertFrom-Json
                    foreach ($sm in @($sArr)) {
                        if ($sm -and $sm.uid) {
                            $su = Normalize-MwUid ([string]$sm.uid)
                            if ($su -match '^\d{5,10}$') {
                                $voiceMap[$su] = @{ mic = [int]$sm.mic; spk = [int]$sm.spk; talk = [int]$sm.talk }
                            }
                        }
                    }
                } catch {}
            }
        }
    }
    $isSafe = {
        param([string]$cu)
        if (-not ($cu -match '^\d{5,10}$')) { return $false }
        if ($cu -eq $roomOwner -or $cu -eq $selfA -or $cu -eq $selfB -or $exSet.Contains($cu)) { return $false }
        $cuNum = [int64]$cu
        if ($cuNum -ge 1338000000 -and $cuNum -le 1339999999) { return $false }
        return $true
    }
    # Uu tien 1: khach that trong phong KHONG mo voice (0% xung dot YouMe, da nam trong whitelist --guard!)
    foreach ($pu in @($roomPlayers)) {
        $npu = Normalize-MwUid ([string]$pu)
        if ((& $isSafe $npu) -and (-not $voiceMap.ContainsKey($npu))) { return @{ uid = $npu; isRoster = $true } }
    }
    # Uu tien 2: thanh vien trong YouMe dang tat ca mic lan loa
    foreach ($kvV in $voiceMap.GetEnumerator()) {
        if ((& $isSafe $kvV.Key) -and $kvV.Value.mic -le 0 -and $kvV.Value.spk -le 0 -and $kvV.Value.talk -eq 0) {
            return @{ uid = $kvV.Key; isRoster = $true }
        }
    }
    # Uu tien 3: thanh vien trong YouMe dang tat mic & khong noi
    foreach ($kvV in $voiceMap.GetEnumerator()) {
        if ((& $isSafe $kvV.Key) -and $kvV.Value.mic -le 0 -and $kvV.Value.talk -eq 0) {
            return @{ uid = $kvV.Key; isRoster = $true }
        }
    }
    # Uu tien 4: preferUid neu khong dang noi
    $np = Normalize-MwUid $preferUid
    if ((& $isSafe $np) -and ((-not $voiceMap.ContainsKey($np)) -or ($voiceMap[$np].mic -le 0 -and $voiceMap[$np].talk -eq 0))) {
        return @{ uid = $np; isRoster = $true }
    }
    return @{ uid = (Get-MwSignedVoiceUin $channelId "ai_listen" (Get-Random -Minimum 0 -Maximum 8)); isRoster = $false }
}

function Invoke-DirectScanMapRooms([string[]]$mapIds) {
    $out = New-Object System.Collections.Generic.List[object]
    if (-not $mapIds -or $mapIds.Count -eq 0) { return @{ ok = $false; rooms = @(); error = "empty_map_ids" } }
    $nowTs = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $selfU = if ($OwnerUin -match '^\d{5,}$') { $OwnerUin } else { "1320892358" }
    $urls = New-Object System.Collections.Generic.List[string]
    $uas  = New-Object System.Collections.Generic.List[string]
    $wids = New-Object System.Collections.Generic.List[string]
    foreach ($wid in $mapIds) {
        if (-not $wid) { continue }
        $q = "cmd=get_map_room_list_show_oversea&map_type=$wid&time=$nowTs&uin=$selfU"
        $auth = Get-Md5HexLower ($q + "f5711eb1640712de051e5aedc35329c3")
        $urls.Add("http://openroom-vnz.miniworldgame.com:8080/server/room?$q&auth=$auth&ver=1.7.15&apdqs=1&channel=999&country=VN&language=10")
        $uas.Add("MiniWorld/1.7.15")
        $wids.Add([string]$wid)
    }
    if ($urls.Count -eq 0) { return @{ ok = $false; rooms = @(); error = "empty_urls" } }
    $bodies = [MwFastWeb]::FetchParallel($urls.ToArray(), $uas.ToArray(), 5000)
    $okPages = 0
    for ($i = 0; $i -lt $bodies.Length; $i++) {
        $raw = $bodies[$i]
        $wid = $wids[$i]
        if (-not $raw) { continue }
        try {
            $data = $raw | ConvertFrom-Json
            if (-not $data -or ([string]$data.map_type -ne $wid)) { continue }
            $okPages++
            if ($data.roomlist) {
                foreach ($item in @($data.roomlist)) {
                    if (-not $item) { continue }
                    $cm = if ($null -ne $item.connect_mode) { [int]$item.connect_mode } else { 0 }
                    $pt = if ($null -ne $item.public_type) { [int]$item.public_type } else { 0 }
                    if ($cm -ne 0 -or $pt -ne 0) { continue }
                    $ou = if ($item.uin) { [string]$item.uin } elseif ($item.owneruin) { [string]$item.owneruin } else { "" }
                    $on = if ($item.uname) { [string]$item.uname } elseif ($item.ownername) { [string]$item.ownername } else { "" }
                    $rn = if ($item.room_name) { [string]$item.room_name } elseif ($item.roomname) { [string]$item.roomname } else { "" }
                    $cp = if ($null -ne $item.cur_count) { [int]$item.cur_count } elseif ($null -ne $item.nplayers) { [int]$item.nplayers } else { 0 }
                    $mp = if ($null -ne $item.max_count) { [int]$item.max_count } elseif ($null -ne $item.maxplayers) { [int]$item.maxplayers } else { 6 }
                    $lk = (($null -ne $item.locked -and [int]$item.locked -ne 0) -or ($null -ne $item.passwd -and [int]$item.passwd -ne 0))
                    $out.Add([pscustomobject]@{
                        map_id      = $(if ($item.map_type) { [string]$item.map_type } else { $wid })
                        owner_uin   = $ou
                        owner_name  = $on
                        room_name   = $rn
                        players     = $cp
                        max_players = $mp
                        locked      = $lk
                        is_cloud    = $false
                        room_id     = ""
                    })
                }
            }
            if ($data.rent) {
                foreach ($citem in @($data.rent)) {
                    if (-not $citem) { continue }
                    $rid = if ($citem.roomId) { [string]$citem.roomId } else { "" }
                    $ulist = @()
                    if ($citem.uinList) { $ulist = @($citem.uinList | ForEach-Object { [string]$_ }) }
                    $ou = if ($rid -match '^(\d+)_') { $Matches[1] } elseif ($ulist.Count -gt 0) { $ulist[0] } else { "0" }
                    $lk = (($null -ne $citem.private -and [int]$citem.private -eq 1) -or (-not [string]::IsNullOrEmpty([string]$citem.passwd_md5)))
                    $out.Add([pscustomobject]@{
                        map_id      = $(if ($citem.aid) { [string]$citem.aid } else { $wid })
                        owner_uin   = $ou
                        owner_name  = "CloudHost($ou)"
                        room_name   = "Cloud Room"
                        players     = $(if ($null -ne $citem.uinNum) { [int]$citem.uinNum } else { 0 })
                        max_players = $(if ($null -ne $citem.cap) { [int]$citem.cap } else { 6 })
                        locked      = $lk
                        is_cloud    = $true
                        room_id     = $rid
                    })
                }
            }
        } catch {}
    }
    return @{ ok = ($okPages -gt 0); rooms = $out.ToArray(); error = $(if ($okPages -gt 0) { "" } else { "direct_http_scan_failed" }) }
}

function Get-AutoOpenRoomUins([int]$needCount = 4, [string]$mode = "both", [string[]]$excludeUins = @()) {
    $res = New-Object System.Collections.Generic.List[string]
    if ($needCount -le 0) { return @() }
    $preset = Get-ScanPresetMaps $mode
    $mapIds = $preset.ids
    try {
        $sr = $null
        if ($mapIds.Count -gt 30) {
            $sr = Invoke-DirectScanMapRooms ($mapIds.ToArray())
        }
        if (-not $sr -or (-not $sr.ok)) {
            $reqJson = (@{ cmd = "scan_map_rooms"; map_ids = @($mapIds) } | ConvertTo-Json -Depth 4 -Compress) + "`n"
            $sr = Invoke-IpcJsonLine $reqJson 10000
        }
        if (-not $sr -or (-not $sr.ok)) {
            $sr = Invoke-DirectScanMapRooms ($mapIds.ToArray())
        }
        if (-not $sr -or (-not $sr.ok)) { return @() }
        $exSet = New-Object System.Collections.Generic.HashSet[string]
        foreach ($eu in $excludeUins) {
            $neu = Normalize-MwUid ([string]$eu)
            if ($neu) { $null = $exSet.Add($neu) }
        }
        $cands = @($sr.rooms | Where-Object {
            $_ -and $_.is_cloud -ne $true -and [int]$_.players -gt 0 -and ([string]$_.owner_uin) -match '^\d{5,12}$'
        } | Sort-Object `
            @{ Expression = { -[int]$_.players } }, `
            @{ Expression = { if ($_.locked -eq $true) { 1 } else { 0 } } }
        )
        foreach ($rm in $cands) {
            $ou = Normalize-MwUid ([string]$rm.owner_uin)
            if (-not $ou -or $exSet.Contains($ou)) { continue }
            $null = $exSet.Add($ou)
            $res.Add($ou)
            if ($res.Count -ge $needCount) { break }
        }
    } catch {}
    return $res.ToArray()
}

function Stop-AiMicBridge([string]$onlyRoom = "") {
    if ($onlyRoom -and $onlyRoom -match '(\d{4,12})') {
        $v = [int64]$Matches[1]
        if ($v -lt 1000000000L) { $v += 1000000000L }
        $remUid = [string]$v
        $wasLo = [MwAiVoiceHub]::IsListenOnly()
        $wasSo = [MwAiVoiceHub]::IsSpeakOnly()
        $okRem = [MwAiVoiceHub]::RemoveRemoteRoom($remUid)
        Clear-AiRoomAlertState $remUid
        $left = @([MwAiVoiceHub]::GetRemoteOwners())
        if ($left.Count -gt 0) {
            $script:AiActiveMicBridge = @{ targets = $left; target = [string]$left[0]; isDe = $true; vol = [int]$script:AiBotmicVol; listenOnly = $wasLo; speakOnly = $wasSo }
        } else {
            Set-AutoNoimicWhitelist ""
            $script:AiActiveMicBridge = $null
        }
        Save-AiRoles
        Update-AiLiveHudOverlay $true
        $kindLbl = if ($wasSo) { "phát loa tổng" } elseif ($wasLo) { "nghe 1 chiều" } else { "nối mic" }
        if ($okRem) {
            $leftTxt = if ($left.Count -gt 0) { " (còn $kindLbl`: $($left -join ', '))" } else { " (đã tắt hết)" }
            return "Đã ngắt $kindLbl phòng ${remUid}${leftTxt}."
        }
        return "Phòng $remUid hiện không có trong danh sách $kindLbl."
    }

    $wasLoAll = [MwAiVoiceHub]::IsListenOnly()
    $wasSoAll = [MwAiVoiceHub]::IsSpeakOnly()
    $oldHub = @([MwAiVoiceHub]::GetRemoteOwners())
    $hubCnt = [MwAiVoiceHub]::StopAll()
    Clear-AiRoomAlertState ""
    $was2w = [MwAiVoiceRunner]::IsTwoWayActive()
    $oldOwn = [MwAiVoiceRunner]::GetOwner()
    $wasAny = [MwAiVoiceRunner]::Stop()
    Set-AutoNoimicWhitelist ""
    if ($script:AiActiveMicBridge) {
        $script:AiActiveMicBridge = $null
        Save-AiRoles
    }
    Update-AiLiveHudOverlay $true
    if ($hubCnt -gt 0 -or $was2w -or $wasAny) {
        $lbl = if ($oldHub.Count -gt 0) { ($oldHub -join ", ") } elseif ($oldOwn) { $oldOwn } else { "" }
        $ownPart = if ($lbl) { " ($lbl)" } else { "" }
        $modeTag = if ($wasSoAll) { "phát loa tổng" } elseif ($wasLoAll -or ($wasAny -and -not $was2w -and $hubCnt -eq 0)) { "nghe 1 chiều" } else { "nối mic" }
        return "Đã tắt $modeTag$ownPart (nối chat vẫn giữ nguyên nếu đang bật)."
    }
    return "Hiện chưa bật nghe, phát loa tổng hay nối mic nào."
}

function Get-AiMicBridgeStatus {
    $sum = [MwAiVoiceHub]::GetStatusSummary()
    if ($sum) {
        $vol = [MwAiVoiceHub]::GetVol()
        $ticks = [MwAiVoiceHub]::GetMixTicks()
        $isLo = [MwAiVoiceHub]::IsListenOnly()
        $isSo = [MwAiVoiceHub]::IsSpeakOnly()
        $segs = New-Object System.Collections.Generic.List[string]
        $idx = 1
        foreach ($p in ($sum -split '\|')) {
            $f = $p -split ':'
            if ($f.Length -ge 5) {
                $ow = $f[0]; $al = ($f[1] -eq '1'); $up = $f[2]; $inK = $f[3]; $outK = $f[4]
                $st = if ($al) { "sống ${up}s" } else { "mất" }
                $segs.Add($(if ($isSo) { "P${idx}(${ow}: $st, phát=${outK}KB)" } elseif ($isLo) { "P${idx}(${ow}: $st, thu=${inK}KB)" } else { "P${idx}(${ow}: $st, thu=${inK}KB, phát=${outK}KB)" }))
                $idx++
            }
        }
        $hdrTag = if ($isSo) { "PHÁT LOA TỔNG 1 CHIỀU" } elseif ($isLo) { "CHỈ NGHE 1 CHIỀU" } else { "NỐI MIC MIX-MINUS" }
        return "[$hdrTag $($segs.Count) MAP | Vol ${vol}% | ticks=$ticks] " + ($segs -join " | ")
    }
    if ([MwAiVoiceRunner]::IsTwoWayActive()) {
        $inf = ([MwAiVoiceRunner]::GetTwoWayInfo()) -split '\|'
        return "[NỐI MIC 2 CHIỀU] Phòng $($inf[1]) | Vol $($inf[2])% | $($inf[3])s"
    }
    if ([MwAiVoiceRunner]::IsAlive()) {
        return "Hiện đang chạy botmic 1 chiều phòng $([MwAiVoiceRunner]::GetOwner()) (vol $([MwAiVoiceRunner]::GetRelayVol())%). Gõ /AI noi mic hoặc /AI noi 4 map để dùng bộ trộn 4 map."
    }
    return "Nối mic / loa tổng đang TẮT. Dùng: /AI noi 4 map [UID1..4] (nói cùng lúc 4 map), /AI noimic <UID1..4> (2 chiều), hoặc /AI nghe <UID1..4> (chỉ nghe)."
}

function Start-AiMicBridge([string]$rawTarget = "", [string]$rawModeOrFlag = "", [string]$rosterText = "", [hashtable]$recentMap = $null, [bool]$alsoBridgeChat = $false, [bool]$listenOnly = $false, [bool]$privateSpeaker = $false, [bool]$speakOnly = $false) {
    $exePath = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_voice_relay.exe" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_voice_relay.exe" }
    if (-not (Test-Path $exePath)) { $exePath = "C:\Users\PC\Desktop\mw_bot_cpp\mw_voice_relay.exe" }
    if (-not (Test-Path $exePath)) { return "Không tìm thấy mw_voice_relay.exe." }

    if ($speakOnly) { $listenOnly = $false; $privateSpeaker = $false }

    $normUid = {
        param([string]$u)
        $d = ($u -replace '\D', '')
        if (-not $d -or $d.Length -gt 12) { return "" }
        $v = [int64]0
        if (-not [int64]::TryParse($d, [ref]$v) -or $v -le 0) { return "" }
        if ($v -lt 1000000000L) { $v += 1000000000L }
        return [string]$v
    }

    $live = Get-LocalLiveVoiceInfo
    $localChan = Get-CurrentYouMeChannel
    if (-not $localChan -and $live.channelId -like '*_229546948ed9bc3008943cfed67b91e7') { $localChan = $live.channelId }
    if ((-not $privateSpeaker) -and (-not $localChan)) {
        return "Không lấy được kênh thoại YouMe của phòng hiện tại (hãy vào trong phòng trước)."
    }
    $localHost = if ($live.hostUin) { & $normUid $live.hostUin } elseif ($script:RoomOwner -match '^\d{4,12}$') { & $normUid $script:RoomOwner } else { "" }
    $myOwnUid = & $normUid (Get-ActiveOwnerUin)

    $appendMode = ($rawModeOrFlag -eq "add")
    $autoFillFour = ($rawModeOrFlag -eq "autofill4")
    $tRaw = ([string]$rawTarget).Trim().Trim("'", '"', '.', ',', '!', '?')
    if ($tRaw -match '(?i)^(?:them|thêm|add)\s+(.+)$') {
        $appendMode = $true
        $tRaw = $Matches[1].Trim()
    }
    $tNorm = (Remove-Diacritics $tRaw.ToLower()).Trim()
    $tNormClean = ($tNorm -replace '^(?:tu\s*day\s*)?(?:toi|den|sang|qua|voi|vao)\s+', '' -replace '(?:^|\s+)(?:2\s*ben(?:\s*2)?\s*(?:noi\s*)?mic|2\s*chieu|1\s*chieu|mot\s*chieu|cung\s*luc|di|nha|nhe|voi)\s*$', '').Trim()
    $tClean = ($tRaw -replace '(?i)^(?:từ\s*đây\s*|tu\s*day\s*)?(?:tới|đến|sang|qua|với|vào|toi|den|voi|vao)\s+', '' -replace '(?i)(?:^|\s+)(?:2\s*bên|2\s*ben|2\s*chiều|2\s*chieu|1\s*chiều|1\s*chieu|cùng\s*lúc|cung\s*luc|đi|nha|nhé|di|nhe|với|voi)\s*$', '').Trim()

    $scanModeAuto = "both"
    $isAutoToken = $false
    if (-not $tNormClean -or $tNormClean -match '^(?:dang\s*noi|dang\s*xem|hien\s*tai|phong\s*kia|phong\s*nay|het|tat\s*ca|toan\s*bo|4\s*(?:map|phong)|het\s*4\s*(?:map|phong)|ca\s*4\s*(?:map|phong)|dong\s*nhat|dang\s*mo|hat|ca\s*hat|karaoke|chat|tro\s*chuyen|tam\s*su|chill)(?:\s+(?:hat|ca\s*hat|karaoke|chat|tro\s*chuyen|tam\s*su|chill|dong\s*nhat|dang\s*mo))?$') {
        $isAutoToken = $true
        if ($tNormClean -match '\b(?:hat|ca\s*hat|karaoke)\b') { $scanModeAuto = "hat"; $autoFillFour = $true }
        elseif ($tNormClean -match '\b(?:chat|tro\s*chuyen|tam\s*su|chill)\b') { $scanModeAuto = "chat"; $autoFillFour = $true }
        elseif ($tNormClean -match '(?:4\s*(?:map|phong)|dong\s*nhat|dang\s*mo|toan\s*bo|tat\s*ca)') { $autoFillFour = $true }
    }

    $targetList = New-Object System.Collections.Generic.List[string]
    if ($isAutoToken) {
        # 1) Uu tien lay tat ca cac phong dang noi chat trong MwAiChatHub (toi da 4 phong ngoai)
        $hubChatOwners = @([MwAiChatHub]::GetOwners())
        foreach ($ho in $hubChatOwners) {
            $nho = & $normUid $ho
            if ($nho -and $nho -ne $localHost -and (-not $targetList.Contains($nho)) -and $targetList.Count -lt 4) {
                $targetList.Add($nho)
            }
        }
        # 2) Khi noi 4 map (autoFillFour) hoac chua co phong nao trong noichat, tu dong bu them cac phong dong nhat dang mo cho du 4 map
        if ($speakOnly -and (($autoFillFour -and $targetList.Count -lt 4) -or $targetList.Count -eq 0)) {
            $needMore = 4 - $targetList.Count
            $exAuto = New-Object System.Collections.Generic.List[string]
            if ($localHost) { $exAuto.Add($localHost) }
            foreach ($exT in $targetList) { $exAuto.Add($exT) }
            $autoPicked = @(Get-AutoOpenRoomUins $needMore $scanModeAuto ($exAuto.ToArray()))
            foreach ($ap in $autoPicked) {
                if ($ap -and $ap -ne $localHost -and (-not $targetList.Contains($ap)) -and $targetList.Count -lt 4) {
                    $targetList.Add($ap)
                }
            }
        }
        if ($targetList.Count -eq 0) {
            if ($script:AiChatResolvedOwner -match '^\d{5,12}$') { $targetList.Add((& $normUid $script:AiChatResolvedOwner)) }
            elseif ([MwAiVoiceRunner]::IsAlive() -and [MwAiVoiceRunner]::GetOwner() -match '^\d{5,12}$') { $targetList.Add((& $normUid ([MwAiVoiceRunner]::GetOwner()))) }
            elseif ($myOwnUid -and $localHost -and $myOwnUid -ne $localHost) { $targetList.Add($myOwnUid) }
        }
        if ($targetList.Count -eq 0) {
            if ($speakOnly) {
                return "Chưa tìm thấy phòng đang mở nào để phát loa tổng! Dùng: /AI noi 4 map <UID1> [UID2] [UID3] [UID4]."
            }
            return "Chưa rõ phòng cần nối mic! Dùng: /AI noimic <UID1> [UID2] [UID3] [UID4] (tối đa 4 phòng ngoài + phòng này = 5 phòng)."
        }
    } elseif ($tNormClean -match '^(?:map\s*(?:cua\s*)?(?:toi|minh|em|anh)|phong\s*(?:cua\s*)?(?:toi|minh|em|anh)|nha\s*(?:toi|minh))$') {
        if ($myOwnUid -and $myOwnUid -ne $localHost) { $targetList.Add($myOwnUid) }
        else { return "Bạn đang đứng sẵn trong map của mình ($myOwnUid) rồi! Hãy gõ: /AI noimic <UID1> [UID2] [UID3] [UID4]." }
    } else {
        $rawToks = @($tClean -split '[\s,;|+]+' | Where-Object {
            $_ -and $_ -notmatch '^(?i)(?:map|phòng|phong|tới|đến|với|và|va|toi|den|voi|cùng|cung|lúc|luc|hết|het|cả|ca|chat|mic|loa|tổng|tong|2|3|4)$'
        })
        foreach ($tk in $rawToks) {
            if ($targetList.Count -ge 4) { break }
            $candUid = ""
            if ($tk -match '^\d{4,12}$') { $candUid = & $normUid $tk }
            else {
                $rTk = Resolve-TargetUid $tk $rosterText $recentMap
                if ($rTk) { $candUid = & $normUid $rTk }
            }
            if ($candUid -match '^\d{5,12}$' -and $candUid -ne $localHost -and (-not $targetList.Contains($candUid))) {
                $targetList.Add($candUid)
            }
        }
    }

    if ($targetList.Count -eq 0) {
        return "Không tìm thấy phòng hợp lệ trong '$rawTarget'. Dùng: /AI noi 4 map <UID1..4> hoặc /AI noimic <UID1..4>."
    }

    # Tat botmic 1 chieu cu (neu co) de tranh trung kenh YouMe
    if ([MwAiVoiceRunner]::IsAlive()) { $null = [MwAiVoiceRunner]::Stop() }

    # Phan giai kenh YouMe + danh sach khach cua tung phong dich
    $specs = New-Object System.Collections.Generic.List[hashtable]
    $wantedOwners = New-Object System.Collections.Generic.HashSet[string]
    foreach ($tu in $targetList) {
        $rid = ""
        $roomOwner = $tu
        $rPlayers = New-Object System.Collections.Generic.List[string]
        try {
            $reqLine = (@{ cmd = "query_uid"; uin = [int64]$tu } | ConvertTo-Json -Compress) + "`n"
            $ir = Invoke-IpcJsonLine $reqLine 3000
            if ($ir -and $ir.ok -and $ir.room -and $ir.room.room_id) {
                $rid = [string]$ir.room.room_id
                if ($rid -match '^(\d{5,10})_') { $roomOwner = & $normUid $Matches[1] }
                elseif ($rid -match '^\d{5,10}$') { $roomOwner = & $normUid $rid }
                if ($ir.room_players) {
                    foreach ($rp in @($ir.room_players)) {
                        $ru = if ($null -ne $rp.uin) { [string]$rp.uin } else { [string]$rp }
                        if ($ru -match '^\d{4,12}$') {
                            $nru = & $normUid $ru
                            if ($nru -and (-not $rPlayers.Contains($nru))) { $rPlayers.Add($nru) }
                        }
                    }
                }
                if ($ir.room.players) {
                    foreach ($rp in @($ir.room.players)) {
                        $ru = if ($null -ne $rp.uin) { [string]$rp.uin } else { [string]$rp }
                        if ($ru -match '^\d{4,12}$') {
                            $nru = & $normUid $ru
                            if ($nru -and (-not $rPlayers.Contains($nru))) { $rPlayers.Add($nru) }
                        }
                    }
                }
                if ($ir.friend_info -and $ir.friend_info.roomstatus -and $ir.friend_info.roomstatus.uinlist) {
                    foreach ($ru in ([string]$ir.friend_info.roomstatus.uinlist -split ',')) {
                        if ($ru.Trim() -match '^\d{4,12}$') {
                            $nru = & $normUid $ru.Trim()
                            if ($nru -and (-not $rPlayers.Contains($nru))) { $rPlayers.Add($nru) }
                        }
                    }
                }
            } else {
                $hInfo = Resolve-HeadlessUidInfo $tu
                if ($hInfo -and $hInfo.ok) {
                    if ($hInfo.room_id) { $rid = [string]$hInfo.room_id }
                    if ($hInfo.room_owner) { $roomOwner = & $normUid ([string]$hInfo.room_owner) }
                    foreach ($rp in @($hInfo.players)) {
                        $nru = & $normUid ([string]$rp.uin)
                        if ($nru -and (-not $rPlayers.Contains($nru))) { $rPlayers.Add($nru) }
                    }
                }
            }
        } catch {}
        $rKey = if ($rid -match '^(\d+)_(.+)$') { Get-Md5HexLower $rid } elseif ($rid) { $rid } else { $roomOwner }
        $rChan = "${rKey}_229546948ed9bc3008943cfed67b91e7"
        if ($rChan -ieq $localChan -or ($localHost -and $roomOwner -eq $localHost)) { continue }
        if ($wantedOwners.Add($roomOwner)) {
            $specs.Add(@{ owner = $roomOwner; chan = $rChan; players = $rPlayers.ToArray(); origUid = $tu })
        }
    }
    if ($specs.Count -eq 0) {
        return "Các UID vừa nhập đều là chính phòng hiện tại ($localHost) nên không thể tự nối mic!"
    }
    if ((-not $privateSpeaker) -and ($specs.Count -ge 2 -or $alsoBridgeChat)) {
        $ackLabel = if ($speakOnly) { "loa tổng" } elseif ($listenOnly) { "nghe 1 chiều" } elseif ($alsoBridgeChat) { "mic + chat" } else { "nối mic" }
        $ackOwners = @($specs | ForEach-Object { $_.owner }) -join ", "
        $null = Send-YellowRoomChat "Đang kết nối $ackLabel $($specs.Count) phòng ($ackOwners), chờ vài giây..."
    }

    # Neu khong phai 'them', dong cac phong mic cu khong nam trong danh sach moi (giu nguyen phong trung!)
    if (-not $appendMode) {
        foreach ($oldOw in @([MwAiVoiceHub]::GetRemoteOwners())) {
            if (-not $wantedOwners.Contains($oldOw)) {
                $null = [MwAiVoiceHub]::RemoveRemoteRoom($oldOw)
            }
        }
    }

    $useVol = [Math]::Max(0, [Math]::Min(200, [int]$script:AiBotmicVol))
    $usedUins = New-Object System.Collections.Generic.List[string]

    # Che do NGHE RIENG RA TAI NGHE/LOA MAY (1 tien trinh duy nhat, 0 phat vao phong, 0 gui mic sang phong kia, 0 spam chat)
    if ($privateSpeaker) {
        $null = [MwAiVoiceHub]::StopAll()
        Set-AutoNoimicWhitelist ""
        $sp0 = $specs[0]
        $pickP = Select-SafeYouMeListenerUid $exePath $sp0.chan $sp0.owner $sp0.players $sp0.origUid ($usedUins.ToArray())
        $privListenUin = [string]$pickP.uid
        $stPriv = [MwAiVoiceRunner]::StartBridgeListener($exePath, $sp0.chan, $privListenUin, $sp0.owner, $true, "", "", $useVol, 9500)
        if ($stPriv -and $stPriv.StartsWith("READY ")) {
            $script:AiActiveMicBridge = $null
            Save-AiRoles
            Update-AiLiveHudOverlay $true
            return "Đã bật nghe riêng ra loa máy phòng $($sp0.owner) (1 chiều thụ động, không phát vào phòng mình, không nối mic sang bên kia). Tắt: /AI tat nghe."
        }
        return "Không mở được nghe riêng phòng $($sp0.owner) ($stPriv)."
    }

    # 1) Dam bao node LOCAL (phong hien tai) trong bo tron
    # - speakOnly=true : LOCAL chi thu (HasListen=true, HasRelay=false) -> phat 1 chieu ra toi da 4 map, khong vong tieng 4 map nguoc ve!
    # - listenOnly=true: LOCAL chi phat (HasListen=false, HasRelay=true) -> 0% lo tieng phong minh!
    # - 2 chieu        : LOCAL ca thu + phat (Mix-Minus).
    $locEnableListen = (-not $listenOnly)
    $locEnableRelay  = (-not $speakOnly)
    $localRelayUin = ""
    if ($locEnableRelay) {
        $localRelayUin = Get-MwSignedVoiceUin $localChan "ai_relay" 0
        $usedUins.Add($localRelayUin)
    }
    $localListenUin = ""
    if ($locEnableListen) {
        $localListenUin = Get-MwSignedVoiceUin $localChan "ai_listen" 0
        $usedUins.Add($localListenUin)
        Set-AutoNoimicWhitelist $localListenUin
        Start-Sleep -Milliseconds 350
    } else {
        Set-AutoNoimicWhitelist ""
    }
    $stLoc = [MwAiVoiceHub]::EnsureLocal($exePath, $localChan, $localListenUin, $localRelayUin, $useVol, 13000, $locEnableListen, $locEnableRelay)
    if (-not ($stLoc -and ($stLoc.StartsWith("READY ") -or $stLoc.StartsWith("REUSED ")))) {
        Start-Sleep -Milliseconds 400
        $stLoc = [MwAiVoiceHub]::EnsureLocal($exePath, $localChan, $localListenUin, $localRelayUin, $useVol, 13000, $locEnableListen, $locEnableRelay)
    }
    if (-not ($stLoc -and ($stLoc.StartsWith("READY ") -or $stLoc.StartsWith("REUSED ")))) {
        Set-AutoNoimicWhitelist ""
        $null = [MwAiVoiceHub]::StopAll()
        return "Không mở được đầu voice phòng hiện tại ($stLoc)."
    }

    # 2) Gan tung phong ngoai (toi da 4 phong ngoai) voi 1 lan thu lai tu dong
    $remEnableListen = (-not $speakOnly)
    $remEnableRelay  = (-not $listenOnly)
    $failList = New-Object System.Collections.Generic.List[string]
    $rIdx = 0
    foreach ($sp in $specs) {
        $slotSalt = 1 + ($rIdx % 7)
        $remoteRelayUin = ""
        if ($remEnableRelay) {
            $remoteRelayUin = Get-MwSignedVoiceUin $sp.chan "ai_relay" $slotSalt
            $usedUins.Add($remoteRelayUin)
        }
        $remoteListenUin = ""
        if ($remEnableListen) {
            $remoteListenUin = Get-MwSignedVoiceUin $sp.chan "ai_listen" $slotSalt
            $usedUins.Add($remoteListenUin)
        }
        $stRem = [MwAiVoiceHub]::AddRemoteRoom($exePath, $sp.owner, $sp.chan, $remoteListenUin, $remoteRelayUin, $useVol, 14000, $remEnableListen, $remEnableRelay)
        if (-not ($stRem -and ($stRem.StartsWith("READY ") -or $stRem.StartsWith("REUSED ")))) {
            Start-Sleep -Milliseconds 400
            $stRem = [MwAiVoiceHub]::AddRemoteRoom($exePath, $sp.owner, $sp.chan, $remoteListenUin, $remoteRelayUin, $useVol, 14000, $remEnableListen, $remEnableRelay)
        }
        if ($stRem -and ($stRem.StartsWith("READY ") -or $stRem.StartsWith("REUSED "))) {
            $null = Write-BridgeLog "[AI-MICBRIDGE] HUB_ADD $stRem listenOnly=$listenOnly speakOnly=$speakOnly listen=$remoteListenUin relay=$remoteRelayUin vol=$useVol"
        } else {
            $failList.Add("$($sp.owner) ($stRem)")
            $null = Write-BridgeLog "[AI-MICBRIDGE] HUB_FAIL owner=$($sp.owner) err=$stRem"
        }
        $rIdx++
    }
    if ($usedUins.Count -gt 0) { Set-AutoNoimicWhitelist ($usedUins -join ",") }

    $activeRem = @([MwAiVoiceHub]::GetRemoteOwners())
    if ($activeRem.Count -eq 0) {
        $null = [MwAiVoiceHub]::StopAll()
        Set-AutoNoimicWhitelist ""
        return "Không mở được kênh thoại phòng nào: $($failList -join '; ')."
    }

    $script:AiActiveMicBridge = @{ targets = $activeRem; target = [string]$activeRem[0]; isDe = $true; vol = $useVol; listenOnly = $listenOnly; speakOnly = $speakOnly }
    Save-AiRoles
    Update-AiLiveHudOverlay $true

    $chatNote = ""
    if ($alsoBridgeChat) {
        $chatRes = Start-AiChatBridge ($activeRem -join " ") "" $rosterText $recentMap
        if ($script:AiChatBridgeTargets.Count -gt 0) {
            $chatNote = " + đã nối chat $($script:AiChatBridgeTargets.Count) phòng"
        } else {
            $chatNote = " | Nối chat chưa vào được ($chatRes)"
        }
    }
    $failSuffix = if ($failList.Count -gt 0) { " | Lỗi: $($failList -join ', ')" } else { "" }
    if ($speakOnly) {
        return "Đã bật LOA TỔNG nói cùng lúc sang $($activeRem.Count) map ($($activeRem -join ', '), vol ${useVol}%, 1 chiều từ phòng này ra — không dội tiếng 4 map ngược về)$failSuffix. Thêm: /AI noi them <UID> | Tắt: /AI tat noi."
    }
    if ($listenOnly) {
        return "Đã bật CHỈ NGHE 1 chiều $($activeRem.Count) phòng ($($activeRem -join ', ') -> phát vào phòng này, vol ${useVol}%, KHÔNG nối mic sang bên kia)$failSuffix. Thêm: /AI nghe them <UID> | Tắt: /AI tat nghe."
    }
    $totalRooms = $activeRem.Count + 1
    return "Đã nối mic Mix-Minus $totalRooms phòng (phòng này + $($activeRem -join ', '), vol ${useVol}%, chống vọng tuyệt đối$chatNote)$failSuffix. Thêm: /AI noimic them <UID> | Tắt: /AI tat noi mic."
}

$script:AiVoiceRoomPlayersCache = @()
$script:AiVoiceLastChatErr = ""
$script:AiVoiceLastMicMap = @{}
$script:AiBotmicVol = 75
$script:AiActiveWatch = $null
$script:AiActiveMicBridge = $null
$script:AiChatWatchDedup = @{}

function Resolve-ShortNick([string]$uid, [hashtable]$recentMap = $null) {
    $u = Normalize-MwUid $uid
    if (-not $u) { return $uid }
    if ($recentMap -and $recentMap.ContainsKey($u) -and $recentMap[$u]) { return [string]$recentMap[$u] }
    if ($script:ProfileCache -and $script:ProfileCache.ContainsKey($u) -and $script:ProfileCache[$u].data.nick) {
        return [string]$script:ProfileCache[$u].data.nick
    }
    try {
        $d = Get-MwProfileCard $u
        if ($d -and $d.nick) { return [string]$d.nick }
    } catch {}
    return $u
}

function Build-AiBotmicDetailLines([hashtable]$recentMap = $null) {
    $lines = New-Object System.Collections.Generic.List[string]
    if (-not [MwAiVoiceRunner]::IsAlive()) {
        $lines.Add("#c00e5ff[LOA PHÒNG] #RĐã tắt — Hiện không có phiên ?botmic nào đang chạy.")
        return @($lines)
    }
    $own = [MwAiVoiceRunner]::GetOwner()
    $spf = [MwAiVoiceRunner]::GetSpoof()
    $isDe = [MwAiVoiceRunner]::GetIsDe()
    $upS = [MwAiVoiceRunner]::UptimeSec()
    $mm = [int][Math]::Floor($upS / 60)
    $ss = $upS % 60
    $upFmt = "{0:00}:{1:00}" -f $mm, $ss
    $beatClk = [MwAiVoiceRunner]::GetLastBeatLocal()
    $rLbl = [MwAiVoiceRunner]::GetRoomLabel()
    if (-not $rLbl) { $rLbl = "phòng $own" }

    # Merge roomPlayers + live YouMe MEMBERS JSON (same logic as Discord formatVoiceMembersBlock)
    $rows = [ordered]@{}
    foreach ($pu in @($script:AiVoiceRoomPlayersCache)) {
        $nu = Normalize-MwUid ([string]$pu)
        if ($nu -match '^\d{5,10}$' -and (-not $rows.Contains($nu))) {
            $rows[$nu] = @{ uid = $nu; mic = -1; spk = -1; talk = 0; inVoice = $false; isHost = ($nu -eq $own) }
        }
    }
    $mJson = [MwAiVoiceRunner]::GetMembersJson()
    if ($mJson -and $mJson.StartsWith('[')) {
        try {
            $mArr = $mJson | ConvertFrom-Json
            foreach ($vm in @($mArr)) {
                if (-not $vm -or -not $vm.uid) { continue }
                $vu = Normalize-MwUid ([string]$vm.uid)
                if (-not ($vu -match '^\d{5,10}$')) { continue }
                $vNum = [int64]$vu
                if ($vNum -ge 1338100000 -and $vNum -le 1338999999) { continue }
                if (-not $rows.Contains($vu)) {
                    $rows[$vu] = @{ uid = $vu; mic = -1; spk = -1; talk = 0; inVoice = $true; isHost = ($vu -eq $own) }
                }
                $rows[$vu].inVoice = $true
                if ($null -ne $vm.mic)  { $rows[$vu].mic  = [int]$vm.mic }
                if ($null -ne $vm.spk)  { $rows[$vu].spk  = [int]$vm.spk }
                if ($null -ne $vm.talk) { $rows[$vu].talk = [int]$vm.talk }
            }
        } catch {}
    }
    if (-not $rows.Contains($own) -and $own -match '^\d{5,10}$') {
        $rows[$own] = @{ uid = $own; mic = -1; spk = -1; talk = 0; inVoice = $false; isHost = $true }
    }

    $modeTag = if ($isDe) { "đè UID $spf" } else { "UID $spf" }
    $lines.Add("#c00e5ff[LOA PHÒNG] #Y$rLbl ($($rows.Count) người) #cffffff— #GĐang sống #cffffff(nhịp $beatClk • $upFmt | $modeTag)")

    $shown = 0
    foreach ($kv in $rows.GetEnumerator()) {
        $r = $kv.Value
        $nm = Resolve-ShortNick $r.uid $recentMap
        if ($nm.Length -gt 18) { $nm = $nm.Substring(0, 18) }
        $hostTag = if ($r.isHost) { " [Chủ]" } else { "" }
        $micTxt = if ($r.talk -eq 1) { "#GĐang nói (Mic Bật)" }
                  elseif ($r.mic -eq 1) { "#GĐang mở mic" }
                  elseif ($r.inVoice -and $r.mic -eq 0 -and $r.spk -eq 1) { "#YTrong loa (Tắt mic)" }
                  elseif ($r.inVoice) { "#cffffffTrong voice" }
                  else { "#c999999Không" }
        $lines.Add("#cffffff• $($r.uid) | #Y$nm$hostTag #cffffff— Mic: $micTxt")
        $shown++
        if ($shown -ge 8) { break }
    }

    # Chat watcher status line (same as Discord renderChatFeedBlock)
    if ([MwAiChatWatchRunner]::IsAlive()) {
        $cCnt = [MwAiChatWatchRunner]::GetMsgCount()
        $cEp = ""
        $cUin = [MwAiChatWatchRunner]::GetSpoof()
        try {
            $cj = ([MwAiChatWatchRunner]::GetReadyJson()) | ConvertFrom-Json
            if ($cj.endpoint) { $cEp = [string]$cj.endpoint }
            if ($cj.bot_uin) { $cUin = [string]$cj.bot_uin }
        } catch {}
        $epTag = if ($cEp) { "relay $cEp • " } else { "" }
        $lines.Add("#c00e5ff[CHAT PHÒNG] #GĐang đọc trực tiếp #cffffff(${epTag}UID $cUin • $cCnt tin)")
        $rec = [MwAiChatWatchRunner]::GetRecent()
        if ($rec -and $rec.Count -gt 0) {
            $tailStart = [Math]::Max(0, $rec.Count - 3)
            for ($ri = $tailStart; $ri -lt $rec.Count; $ri++) {
                try {
                    $cm = $rec[$ri] | ConvertFrom-Json
                    $cSpk = if ($cm.speaker) { [string]$cm.speaker } elseif ($cm.uin) { "UID_$($cm.uin)" } else { "HệThống" }
                    $cTxt = ([string]$cm.content).Trim()
                    if ($cTxt.Length -gt 110) { $cTxt = $cTxt.Substring(0, 107) + "..." }
                    $lines.Add("#c00e5ff[Chat] #Y${cSpk}: #cffffff$cTxt")
                } catch {}
            }
        }
    } elseif ($script:AiVoiceLastChatErr) {
        $lines.Add("#c00e5ff[CHAT PHÒNG] #RChưa nối: $($script:AiVoiceLastChatErr)")
    } else {
        $lines.Add("#c00e5ff[CHAT PHÒNG] #YĐang tắt (gõ /AI ?botchat de $own để bật riêng)")
    }

    $lines.Add("#Y[Lệnh] /AI botmic (xem lại bảng) | /AI tat botmic (ngắt cả loa + chat)")
    return @($lines)
}

$script:AiChatBoardAutoOn = $false
$script:AiChatBoardLastPushUtc = [DateTime]::MinValue
$script:AiChatBoardIntervalSec = 22

function Build-AiRoomChatBoardLines([hashtable]$recentMap = $null) {
    $out = New-Object System.Collections.Generic.List[string]
    $vAlive = [MwAiVoiceRunner]::IsAlive()
    $cAlive = [MwAiChatWatchRunner]::IsAlive()
    if (-not $vAlive -and (-not $cAlive)) {
        $out.Add("[LOA & CHAT] Hiện chưa kết nối phòng nào.")
        return @($out)
    }

    if ($vAlive) {
        $own = [MwAiVoiceRunner]::GetOwner()
        $spf = [MwAiVoiceRunner]::GetSpoof()
        $isDe = [MwAiVoiceRunner]::GetIsDe()
        $upS = [MwAiVoiceRunner]::UptimeSec()
        $upFmt = "{0:00}:{1:00}" -f [int][Math]::Floor($upS / 60), ($upS % 60)
        $beatClk = [MwAiVoiceRunner]::GetLastBeatLocal()
        $rLbl = [MwAiVoiceRunner]::GetRoomLabel()
        if (-not $rLbl) { $rLbl = "phòng $own" }
        $relayTag = if ([MwAiVoiceRunner]::IsRelayActive()) { "Loa phòng: Bật" } else { "Loa máy" }
        $modeTag = if ($isDe) { "đè $spf" } else { "UID $spf" }

        $rows = [ordered]@{}
        foreach ($pu in @($script:AiVoiceRoomPlayersCache)) {
            $nu = Normalize-MwUid ([string]$pu)
            if ($nu -match '^\d{5,10}$' -and (-not $rows.Contains($nu))) {
                $rows[$nu] = @{ uid = $nu; mic = -1; spk = -1; talk = 0; inVoice = $false; isHost = ($nu -eq $own) }
            }
        }
        $mJson = [MwAiVoiceRunner]::GetMembersJson()
        if ($mJson -and $mJson.StartsWith('[')) {
            try {
                $mArr = $mJson | ConvertFrom-Json
                foreach ($vm in @($mArr)) {
                    if (-not $vm -or -not $vm.uid) { continue }
                    $vu = Normalize-MwUid ([string]$vm.uid)
                    if (-not ($vu -match '^\d{5,10}$')) { continue }
                    $vNum = [int64]$vu
                    if ($vNum -ge 1338100000 -and $vNum -le 1338999999) { continue }
                    if (-not $rows.Contains($vu)) {
                        $rows[$vu] = @{ uid = $vu; mic = -1; spk = -1; talk = 0; inVoice = $true; isHost = ($vu -eq $own) }
                    }
                    $rows[$vu].inVoice = $true
                    if ($null -ne $vm.mic)  { $rows[$vu].mic  = [int]$vm.mic }
                    if ($null -ne $vm.spk)  { $rows[$vu].spk  = [int]$vm.spk }
                    if ($null -ne $vm.talk) { $rows[$vu].talk = [int]$vm.talk }
                }
            } catch {}
        }
        if (-not $rows.Contains($own) -and $own -match '^\d{5,10}$') {
            $rows[$own] = @{ uid = $own; mic = -1; spk = -1; talk = 0; inVoice = $false; isHost = $true }
        }

        $out.Add("[LOA] $rLbl ($($rows.Count) người) | Sống $upFmt ($beatClk) | $modeTag | $relayTag")

        # Ghep danh sach tung thanh vien + trang thai mic chi tiet gon vao 1-2 dong chat phong
        $curLn = "[MIC] "
        $mc = 0
        foreach ($kv in $rows.GetEnumerator()) {
            $r = $kv.Value
            $nm = Resolve-ShortNick $r.uid $recentMap
            if ($nm.Length -gt 14) { $nm = $nm.Substring(0, 14) }
            $hTag = if ($r.isHost) { "[Chủ]" } else { "" }
            $mSt = if ($r.talk -eq 1) { "Đang nói" }
                   elseif ($r.mic -eq 1) { "Mở mic" }
                   elseif ($r.inVoice -and $r.mic -eq 0 -and $r.spk -eq 1) { "Tắt mic(Loa)" }
                   elseif ($r.inVoice) { "Voice" }
                   else { "Tắt" }
            $seg = "${nm}${hTag}($($r.uid)): $mSt"
            if ($curLn -eq "[MIC] ") {
                $curLn += $seg
            } elseif (($curLn.Length + 3 + $seg.Length) -le 178) {
                $curLn += " | $seg"
            } else {
                $out.Add($curLn)
                $curLn = "[MIC+] $seg"
            }
            $mc++
            if ($mc -ge 8) { break }
        }
        if ($curLn -ne "[MIC] ") { $out.Add($curLn) }
    }

    if ($cAlive) {
        $cCnt = [MwAiChatWatchRunner]::GetMsgCount()
        $cOwn = if ($script:AiChatResolvedOwner) { $script:AiChatResolvedOwner } else { [MwAiChatWatchRunner]::GetOwner() }
        $cEp = ""
        $cUin = [MwAiChatWatchRunner]::GetSpoof()
        try {
            $cj = ([MwAiChatWatchRunner]::GetReadyJson()) | ConvertFrom-Json
            if ($cj.endpoint) { $cEp = [string]$cj.endpoint }
            if ($cj.bot_uin) { $cUin = [string]$cj.bot_uin }
        } catch {}
        $epTag = if ($cEp) { "$cEp • " } else { "" }
        $lastChatTag = ""
        $rec = [MwAiChatWatchRunner]::GetRecent()
        if ($rec -and $rec.Count -gt 0) {
            try {
                $lcm = $rec[$rec.Count - 1] | ConvertFrom-Json
                $lSpk = if ($lcm.speaker) { [string]$lcm.speaker } else { "UID" }
                $lTxt = ([string]$lcm.content).Trim()
                if ($lTxt.Length -gt 48) { $lTxt = $lTxt.Substring(0, 45) + "..." }
                $lastChatTag = " | Mới nhất: ${lSpk}: $lTxt"
            } catch {}
        }
        $out.Add("[CHAT $cOwn] Đang đọc (${epTag}UID $cUin • $cCnt tin)$lastChatTag")
        if ((-not $vAlive) -and $script:AiVoiceRoomPlayersCache -and $script:AiVoiceRoomPlayersCache.Count -gt 0) {
            $pLn = "[NGƯỜI $cOwn] "
            $pc = 0
            foreach ($pu in @($script:AiVoiceRoomPlayersCache)) {
                $nu = Normalize-MwUid ([string]$pu)
                if ($nu -notmatch '^\d{5,10}$') { continue }
                $nm = Resolve-ShortNick $nu $recentMap
                if ($nm.Length -gt 14) { $nm = $nm.Substring(0, 14) }
                $hTag = if ($nu -eq $cOwn) { "[Chủ]" } else { "" }
                $seg = "${nm}${hTag}($nu)"
                if ($pLn -eq "[NGƯỜI $cOwn] ") { $pLn += $seg }
                elseif (($pLn.Length + 3 + $seg.Length) -le 178) { $pLn += " | $seg" }
                else { $out.Add($pLn); $pLn = "[NGƯỜI+] $seg" }
                $pc++
                if ($pc -ge 10) { break }
            }
            if ($pLn -ne "[NGƯỜI $cOwn] ") { $out.Add($pLn) }
        }
    } elseif ($script:AiVoiceLastChatErr) {
        $out.Add("[CHAT] Chưa nối: $($script:AiVoiceLastChatErr)")
    }
    return @($out)
}

function Show-AiBotmicDetailCard([hashtable]$recentMap = $null) {
    $script:AiChatBoardLastPushUtc = [DateTime]::UtcNow
    $boardLines = Build-AiRoomChatBoardLines $recentMap
    foreach ($bl in $boardLines) {
        $null = Send-YellowRoomChat $bl
        Start-Sleep -Milliseconds 110
    }
    return $boardLines.Count
}

$script:AiHudLastRefreshUtc = [DateTime]::MinValue

function Update-AiLiveHudOverlay([bool]$force = $false) {
    # Tat bang noi desktop theo yeu cau chu nhan: hien thi truc tiep va lien tuc ngay tren khung chat phong
    try { if ([MwAiLiveHud]::IsVisible()) { [MwAiLiveHud]::Hide() } } catch {}
    return
    $vAlive = [MwAiVoiceRunner]::IsAlive()
    $cAlive = [MwAiChatWatchRunner]::IsAlive()
    if (-not $vAlive -and (-not $cAlive)) {
        if ([MwAiLiveHud]::IsVisible()) { [MwAiLiveHud]::Hide() }
        return
    }
    $nowU = [DateTime]::UtcNow
    if ((-not $force) -and ($nowU - $script:AiHudLastRefreshUtc).TotalMilliseconds -lt 900) { return }
    $script:AiHudLastRefreshUtc = $nowU

    $hud = New-Object System.Collections.Generic.List[string]
    if ($vAlive) {
        $own = [MwAiVoiceRunner]::GetOwner()
        $spf = [MwAiVoiceRunner]::GetSpoof()
        $isDe = [MwAiVoiceRunner]::GetIsDe()
        $upS = [MwAiVoiceRunner]::UptimeSec()
        $upFmt = "{0:00}:{1:00}" -f [int][Math]::Floor($upS / 60), ($upS % 60)
        $beatClk = [MwAiVoiceRunner]::GetLastBeatLocal()
        $rLbl = [MwAiVoiceRunner]::GetRoomLabel()
        if (-not $rLbl) { $rLbl = "phòng $own" }

        $rows = [ordered]@{}
        foreach ($pu in @($script:AiVoiceRoomPlayersCache)) {
            $nu = Normalize-MwUid ([string]$pu)
            if ($nu -match '^\d{5,10}$' -and (-not $rows.Contains($nu))) {
                $rows[$nu] = @{ uid = $nu; mic = -1; spk = -1; talk = 0; inVoice = $false; isHost = ($nu -eq $own) }
            }
        }
        $mJson = [MwAiVoiceRunner]::GetMembersJson()
        if ($mJson -and $mJson.StartsWith('[')) {
            try {
                $mArr = $mJson | ConvertFrom-Json
                foreach ($vm in @($mArr)) {
                    if (-not $vm -or -not $vm.uid) { continue }
                    $vu = Normalize-MwUid ([string]$vm.uid)
                    if (-not ($vu -match '^\d{5,10}$')) { continue }
                    $vNum = [int64]$vu
                    if ($vNum -ge 1338100000 -and $vNum -le 1338999999) { continue }
                    if (-not $rows.Contains($vu)) {
                        $rows[$vu] = @{ uid = $vu; mic = -1; spk = -1; talk = 0; inVoice = $true; isHost = ($vu -eq $own) }
                    }
                    $rows[$vu].inVoice = $true
                    if ($null -ne $vm.mic)  { $rows[$vu].mic  = [int]$vm.mic }
                    if ($null -ne $vm.spk)  { $rows[$vu].spk  = [int]$vm.spk }
                    if ($null -ne $vm.talk) { $rows[$vu].talk = [int]$vm.talk }
                }
            } catch {}
        }
        if (-not $rows.Contains($own) -and $own -match '^\d{5,10}$') {
            $rows[$own] = @{ uid = $own; mic = -1; spk = -1; talk = 0; inVoice = $false; isHost = $true }
        }

        $modeTag = if ($isDe) { "đè $spf" } else { "UID $spf" }
        $hud.Add("HDR|LOA PHÒNG: $rLbl ($($rows.Count) người)")
        $hud.Add("OK|Đang sống • nhịp $beatClk • $upFmt • $modeTag")
        $shown = 0
        foreach ($kv in $rows.GetEnumerator()) {
            $r = $kv.Value
            $nm = Resolve-ShortNick $r.uid $RecentPlayers
            if ($nm.Length -gt 18) { $nm = $nm.Substring(0, 18) }
            $hostTag = if ($r.isHost) { " [Chủ]" } else { "" }
            if ($r.talk -eq 1) {
                $hud.Add("OK|• $($r.uid) | $nm$hostTag — ĐANG NÓI (Mic bật)")
            } elseif ($r.mic -eq 1) {
                $hud.Add("OK|• $($r.uid) | $nm$hostTag — Đang mở mic")
            } elseif ($r.inVoice -and $r.mic -eq 0 -and $r.spk -eq 1) {
                $hud.Add("WARN|• $($r.uid) | $nm$hostTag — Trong loa (Tắt mic)")
            } elseif ($r.inVoice) {
                $hud.Add("CHAT|• $($r.uid) | $nm$hostTag — Trong voice")
            } else {
                $hud.Add("DIM|• $($r.uid) | $nm$hostTag — Mic: Không")
            }
            $shown++
            if ($shown -ge 7) { break }
        }
    }

    if ($cAlive) {
        $cCnt = [MwAiChatWatchRunner]::GetMsgCount()
        $cOwn = if ($script:AiChatResolvedOwner) { $script:AiChatResolvedOwner } else { [MwAiChatWatchRunner]::GetOwner() }
        $cEp = ""
        try {
            $cj = ([MwAiChatWatchRunner]::GetReadyJson()) | ConvertFrom-Json
            if ($cj.endpoint) { $cEp = [string]$cj.endpoint }
        } catch {}
        $epTag = if ($cEp) { "$cEp • " } else { "" }
        $hud.Add("HDR|CHAT PHÒNG $cOwn ($epTag$cCnt tin):")
        $rec = [MwAiChatWatchRunner]::GetRecent()
        if ($rec -and $rec.Count -gt 0) {
            $tailStart = [Math]::Max(0, $rec.Count - 7)
            for ($ri = $tailStart; $ri -lt $rec.Count; $ri++) {
                try {
                    $cm = $rec[$ri] | ConvertFrom-Json
                    $cSpk = if ($cm.speaker) { [string]$cm.speaker } elseif ($cm.uin) { "UID_$($cm.uin)" } else { "HệThống" }
                    $cTxt = ([string]$cm.content).Trim()
                    if ($cTxt.Length -gt 65) { $cTxt = $cTxt.Substring(0, 62) + "..." }
                    $hud.Add("CHAT|${cSpk}: $cTxt")
                } catch {}
            }
        } else {
            $hud.Add("DIM|Chưa có tin nhắn mới...")
        }
    } elseif ($script:AiVoiceLastChatErr) {
        $hud.Add("ERR|CHAT: $($script:AiVoiceLastChatErr)")
    }
    $hud.Add("DIM|/AI tat botmic để tắt bảng & ngắt kết nối")
    [MwAiLiveHud]::Update($hud.ToArray())
}

function Get-Md5HexLower([string]$s) {
    $md5 = [Security.Cryptography.MD5]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($s)
        $hash = $md5.ComputeHash($bytes)
        return ([BitConverter]::ToString($hash)).Replace("-", "").ToLower()
    } finally {
        $md5.Dispose()
    }
}

function Get-LocalLiveVoiceInfo {
    $info = @{ hostUin = ""; channelId = ""; players = (New-Object System.Collections.Generic.List[string]) }
    if ($script:HeadlessAiActive) {
        $hOwn = if ([MwHeadlessAiFollower]::IsAlive()) { [MwHeadlessAiFollower]::GetOwner() } else { "" }
        if (-not $hOwn -and $script:HeadlessRoomOwner -match '^\d{5,}$') { $hOwn = $script:HeadlessRoomOwner }
        if (-not $hOwn -and $script:RoomOwner -match '^\d{5,}$') { $hOwn = $script:RoomOwner }
        if ($hOwn -match '^\d{5,}$') { $info.hostUin = Normalize-MwUid $hOwn }
        $hCh = if ([MwHeadlessAiFollower]::IsAlive()) { [MwHeadlessAiFollower]::GetYouMeChannel() } else { "" }
        if (-not $hCh -and $info.hostUin) { $hCh = "$($info.hostUin)_229546948ed9bc3008943cfed67b91e7" }
        if ($hCh) { $info.channelId = $hCh }
        if ($script:HeadlessRoomPlayers -and $script:HeadlessRoomPlayers.Count -gt 0) {
            foreach ($hp in $script:HeadlessRoomPlayers.Keys) {
                $nu = Normalize-MwUid ([string]$hp)
                if ($nu -match '^\d{5,10}$' -and (-not $info.players.Contains($nu))) { $info.players.Add($nu) }
            }
        }
        return $info
    }
    try {
        $lrp = Invoke-IpcEval "if ClientCurGame and ClientCurGame.isInGame and ClientCurGame:isInGame() then local cid = (YouMeVoiceMgr and YouMeVoiceMgr.getChanelID and YouMeVoiceMgr:getChanelID()) or ''; local hu = (ClientCurGame.getHostUin and ClientCurGame:getHostUin()) or 0; local out = tostring(hu)..'|'..tostring(cid); local n=(ClientCurGame.getNumPlayerBriefInfo and ClientCurGame:getNumPlayerBriefInfo()) or 0; for i=0,n-1 do local p=ClientCurGame:getPlayerBriefInfo(i); if p and p.uin then out=out..'|'..tostring(p.uin) end end; return out end; return ''"
        if ($lrp -and $lrp.ok -and $lrp.result) {
            $segs = ([string]$lrp.result) -split '\|'
            if ($segs.Count -ge 2) {
                if ($segs[0] -match '^\d{5,}$') { $info.hostUin = Normalize-MwUid $segs[0] }
                $info.channelId = [string]$segs[1]
                if (-not $info.hostUin -and $info.channelId -match '^(\d{5,10})_') {
                    $info.hostUin = Normalize-MwUid $Matches[1]
                }
                if (-not $info.hostUin -and $info.channelId) {
                    try {
                        $selfQ = Normalize-MwUid (Get-ActiveOwnerUin)
                        if ($selfQ -match '^\d{5,10}$') {
                            $reqS = (@{ cmd = "query_uid"; uin = [int64]$selfQ } | ConvertTo-Json -Compress) + "`n"
                            $irS = Invoke-IpcJsonLine $reqS 2000
                            if ($irS -and $irS.ok -and $irS.room -and $irS.room.room_id) {
                                $sRid = [string]$irS.room.room_id
                                if ($sRid -match '^(\d{5,10})_') { $info.hostUin = Normalize-MwUid $Matches[1] }
                                elseif ($sRid -match '^\d{5,10}$') { $info.hostUin = Normalize-MwUid $sRid }
                            }
                        }
                    } catch {}
                }
                for ($k = 2; $k -lt $segs.Count; $k++) {
                    if ($segs[$k] -match '^\d{5,10}$') {
                        $nu = Normalize-MwUid $segs[$k]
                        if ($nu -and (-not $info.players.Contains($nu))) { $info.players.Add($nu) }
                    }
                }
            }
        }
    } catch {}
    return $info
}

function Start-AiBotmic([string]$rawTarget, [string]$rawSpoof = "", [bool]$isDe = $true, [string]$rosterText = "", [hashtable]$recentMap = $null, [bool]$forcePairChat = $false, [string]$roomTag = "") {
    $exePath = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_voice_relay.exe" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_voice_relay.exe" }
    if (-not (Test-Path $exePath)) { $exePath = "C:\Users\PC\Desktop\mw_bot_cpp\mw_voice_relay.exe" }
    if (-not (Test-Path $exePath)) { $exePath = "C:\Users\PC\Desktop\mw_bot_cpp\mw_voice.exe" }
    if (-not (Test-Path $exePath)) { return "Không tìm thấy mw_voice_relay.exe / mw_voice.exe." }

    $live = Get-LocalLiveVoiceInfo
    $tClean = ([string]$rawTarget).Trim().Trim("'", '"', '.', ',', '!', '?')
    $tCleanNorm = (Remove-Diacritics $tClean.ToLower()).Trim()
    if ($tCleanNorm -match '^(?:(?:phong\s*)?(?:dong(?:\s*nhat)?|full(?:\s*slot)?|day(?:\s*slot|\s*nguoi)?))$') {
        return (Start-AiConnectFullRoom "both" $true $rosterText $recentMap)
    }
    $tgtUid = ""
    if (-not $tClean -or $tClean -match '^(?i)(?:here|nay|phong\s*nay|hien\s*tai|vao|phong)$') {
        if ($live.hostUin) { $tgtUid = $live.hostUin }
        elseif ($script:RoomOwner -match '^\d{5,}$') { $tgtUid = $script:RoomOwner }
        else { return "Chưa rõ phòng cần nghe. Gõ: /AI ?botmic de <UID hoặc tên> [UID đè]." }
    } else {
        $tgtUid = Resolve-TargetUid $tClean $rosterText $recentMap
        if (-not $tgtUid -and $tClean -match '(\d{5,10})') { $tgtUid = Normalize-MwUid $Matches[1] }
    }
    if (-not ($tgtUid -match '^\d{5,10}$')) {
        return "Không tìm thấy người chơi hoặc UID '$rawTarget'."
    }

    $rid = ""
    $roomOwner = $tgtUid
    $roomPlayers = New-Object System.Collections.Generic.List[string]
    try {
        $reqLine = (@{ cmd = "query_uid"; uin = [int64]$tgtUid } | ConvertTo-Json -Compress) + "`n"
        $ir = Invoke-IpcJsonLine $reqLine 3500
        if ($ir -and $ir.ok -and $ir.room -and $ir.room.room_id) {
            $rid = [string]$ir.room.room_id
            if ($rid -match '^(\d{5,10})_') { $roomOwner = Normalize-MwUid $Matches[1] }
            elseif ($rid -match '^\d{5,10}$') { $roomOwner = Normalize-MwUid $rid }
            if ($ir.room.players) {
                foreach ($rp in @($ir.room.players)) {
                    $ru = if ($null -ne $rp.uin) { [string]$rp.uin } else { [string]$rp }
                    if ($ru -match '^\d{5,10}$') {
                        $nru = Normalize-MwUid $ru
                        if ($nru -and (-not $roomPlayers.Contains($nru))) { $roomPlayers.Add($nru) }
                    }
                }
            }
        } else {
            $hInfo = Resolve-HeadlessUidInfo $tgtUid
            if ($hInfo -and $hInfo.ok) {
                if ($hInfo.room_id) { $rid = [string]$hInfo.room_id }
                if ($hInfo.room_owner) { $roomOwner = Normalize-MwUid ([string]$hInfo.room_owner) }
                foreach ($rp in @($hInfo.players)) {
                    $nru = Normalize-MwUid ([string]$rp.uin)
                    if ($nru -and (-not $roomPlayers.Contains($nru))) { $roomPlayers.Add($nru) }
                }
            }
        }
    } catch {}

    $roomKey = $roomOwner
    if ($rid -match '^(\d+)_(.+)$') {
        $roomKey = Get-Md5HexLower $rid
    } elseif ($rid) {
        $roomKey = $rid
    }
    $channelId = "${roomKey}_229546948ed9bc3008943cfed67b91e7"

    $inLocal = ($live.hostUin -and ($live.hostUin -eq $roomOwner -or $live.hostUin -eq $tgtUid -or $live.players.Contains($tgtUid) -or $live.players.Contains($roomOwner)))
    if ($inLocal) {
        if ($live.hostUin) { $roomOwner = $live.hostUin }
        if ($live.channelId -like '*_229546948ed9bc3008943cfed67b91e7') {
            $channelId = $live.channelId
        }
        foreach ($lp in $live.players) {
            if (-not $roomPlayers.Contains($lp)) { $roomPlayers.Add($lp) }
        }
    }

    $selfA = Normalize-MwUid $OwnerUin
    $selfB = Normalize-MwUid $script:LocalClientUin

    $spoofUin = ""
    if ($rawSpoof) {
        $sp = Resolve-TargetUid $rawSpoof $rosterText $recentMap
        if (-not $sp -and $rawSpoof -match '(\d{5,10})') { $sp = Normalize-MwUid $Matches[1] }
        if ($sp -match '^\d{5,10}$') { $spoofUin = $sp }
    }
    if ($isDe -and (-not $spoofUin)) {
        # Quet nhanh kenh YouMe truoc (1.5s) de tranh de trung nguoi dang bat mic/dang hat (khong bi xung dot kick qua lai!)
        $voiceMap = @{}
        $rndScan = Get-MwSignedVoiceUin $channelId "ai_scan" (Get-Random -Minimum 0 -Maximum 8)
        $scanOut = [MwAiVoiceRunner]::ScanChannel($exePath, $channelId, $rndScan, 2, 8000)
        if ($scanOut) {
            foreach ($lineS in ($scanOut -split "`r?`n")) {
                if ($lineS -match '^SCAN\s+(\[.*\])$') {
                    try {
                        $sArr = $Matches[1] | ConvertFrom-Json
                        foreach ($sm in @($sArr)) {
                            if ($sm -and $sm.uid) {
                                $su = Normalize-MwUid ([string]$sm.uid)
                                if ($su -match '^\d{5,10}$') {
                                    $voiceMap[$su] = @{ mic = [int]$sm.mic; spk = [int]$sm.spk; talk = [int]$sm.talk }
                                }
                            }
                        }
                    } catch {}
                }
            }
        }
        $isSafeCandidate = {
            param([string]$cu)
            if (-not ($cu -match '^\d{5,10}$')) { return $false }
            if ($cu -eq $roomOwner -or $cu -eq $selfA -or $cu -eq $selfB) { return $false }
            $cuNum = [int64]$cu
            if ($cuNum -ge 1338000000 -and $cuNum -le 1339999999) { return $false }
            return $true
        }
        # Uu tien 1 (TOT NHAT - 0% xung dot YouMe): khach that trong phong KHONG mo voice
        foreach ($pu in $roomPlayers) {
            if ((& $isSafeCandidate $pu) -and (-not $voiceMap.ContainsKey($pu))) {
                $spoofUin = $pu; break
            }
        }
        # Uu tien 2: thanh vien trong YouMe dang tat ca mic lan loa (mic=0, spk=0, talk=0)
        if (-not $spoofUin) {
            foreach ($kvV in $voiceMap.GetEnumerator()) {
                if ((& $isSafeCandidate $kvV.Key) -and $kvV.Value.mic -le 0 -and $kvV.Value.spk -le 0 -and $kvV.Value.talk -eq 0) {
                    $spoofUin = $kvV.Key; break
                }
            }
        }
        # Uu tien 3: thanh vien trong YouMe dang tat mic & khong noi (khong bao gio da ca si dang hat!)
        if (-not $spoofUin) {
            foreach ($kvV in $voiceMap.GetEnumerator()) {
                if ((& $isSafeCandidate $kvV.Key) -and $kvV.Value.mic -le 0 -and $kvV.Value.talk -eq 0) {
                    $spoofUin = $kvV.Key; break
                }
            }
        }
        # Uu tien 4: muc tieu truyen vao (chi khi khong dang bat mic/noi)
        if (-not $spoofUin -and (& $isSafeCandidate $tgtUid)) {
            if ((-not $voiceMap.ContainsKey($tgtUid)) -or ($voiceMap[$tgtUid].mic -le 0 -and $voiceMap[$tgtUid].talk -eq 0)) {
                $spoofUin = $tgtUid
            }
        }
        # Uu tien 5: neu tat ca khach trong phong deu dang bat mic -> dung UID phu da ky de KHONG da nguoi dang hat
        if (-not $spoofUin) {
            $spoofUin = Get-MwSignedVoiceUin $channelId "ai_listen" 1
        }
    }
    if (-not $spoofUin) {
        $spoofUin = Get-MwSignedVoiceUin $channelId "ai_listen" 1
    }

    $localRoomChan = ""
    if (-not $inLocal) {
        $localRoomChan = Get-CurrentYouMeChannel
        if (-not $localRoomChan -and $live.channelId -like '*_229546948ed9bc3008943cfed67b91e7') { $localRoomChan = $live.channelId }
        if ($localRoomChan -and ($localRoomChan -ieq $channelId)) { $localRoomChan = "" }
    }
    $relayUin = if ($localRoomChan) { Get-MwSignedVoiceUin $localRoomChan "ai_relay" 1 } else { Get-MwSignedVoiceUin $channelId "ai_relay" 1 }
    $useVol = [Math]::Max(0, [Math]::Min(200, [int]$script:AiBotmicVol))
    $stLine = [MwAiVoiceRunner]::StartBridgeListener($exePath, $channelId, $spoofUin, $roomOwner, $isDe, $localRoomChan, $relayUin, $useVol, 9500)
    if ($stLine -and $stLine.StartsWith("READY ")) {
        $spoofLbl = $spoofUin
        if ($recentMap -and $recentMap.ContainsKey($spoofUin) -and $recentMap[$spoofUin]) {
            $spoofLbl = "$($recentMap[$spoofUin]) ($spoofUin)"
        }
        $script:AiVoiceRoomPlayersCache = @($roomPlayers)
        $script:AiVoiceLastChatErr = ""
        $script:AiVoiceLastMicMap = @{}
        $rLbl = if ($roomTag) { $roomTag } else { "phòng $roomOwner" }
        [MwAiVoiceRunner]::SetRoomLabel($rLbl)
        $modeLbl = if ($isDe) { "?botmicde (đè $spoofLbl)" } else { "?botmic (UID $spoofUin)" }
        $chatNote = ""
        if ($forcePairChat -or (-not $inLocal)) {
            $voiceUinList = New-Object System.Collections.Generic.List[string]
            foreach ($pu in @($roomPlayers)) { if ($pu -match '^\d{5,10}$') { $voiceUinList.Add($pu) } }
            $mjInit = [MwAiVoiceRunner]::GetMembersJson()
            if ($mjInit -and $mjInit.StartsWith('[')) {
                foreach ($mm in [regex]::Matches($mjInit, '"uid"\s*:\s*"(\d{5,10})"')) {
                    $vu0 = Normalize-MwUid $mm.Groups[1].Value
                    if ($vu0 -and (-not $voiceUinList.Contains($vu0))) { $voiceUinList.Add($vu0) }
                }
            }
            $cPair = Start-AiBotchat $roomOwner $spoofUin $isDe $false $rosterText $recentMap $true ($voiceUinList.ToArray())
            if ($cPair -like 'OK_PAIRED:*') {
                $chatNote = " + đọc chat (" + $cPair.Substring(10) + ")"
            } elseif ($cPair -like 'ERR_PAIRED:*') {
                $script:AiVoiceLastChatErr = $cPair.Substring(11)
                $chatNote = " (chat: " + $cPair.Substring(11) + ")"
            }
        }
        $null = Show-AiBotmicDetailCard $recentMap
        $script:AiActiveWatch = @{ mode = "botmic"; target = $roomOwner; isDe = $isDe; vol = $useVol }
        Save-AiRoles
        $relayTxt = if ([MwAiVoiceRunner]::IsRelayActive()) { " + phát loa thẳng vào phòng hiện tại" } else { " (loa máy)" }
        return "Hai~ Em đã nối $modeLbl$relayTxt$chatNote tới $rLbl rồi nha~ Chat phòng bên kia sẽ đổ trực tiếp lên chat phòng này! Gõ /AI tat botmic để tắt."
    }
    return "Không vào được loa phòng $roomOwner ($stLine)."
}

if (-not ("MwAiChatWatchRunner" -as [type])) {
    Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

public static class MwAiChatWatchRunner {
    private static readonly object _lk = new object();
    private static readonly ConcurrentQueue<string> _feed = new ConcurrentQueue<string>();
    private static readonly ConcurrentQueue<string> _statusQueue = new ConcurrentQueue<string>();
    private static readonly List<string> _recent = new List<string>();
    private static readonly ConcurrentDictionary<string, Tuple<ManualResetEventSlim, string[]>> _chatmaWaiters = new ConcurrentDictionary<string, Tuple<ManualResetEventSlim, string[]>>();
    private static readonly ConcurrentDictionary<string, DateTime> _bridgeEchoMap = new ConcurrentDictionary<string, DateTime>();
    private static readonly ConcurrentQueue<Tuple<string, string, string>> _bridgeOutQueue = new ConcurrentQueue<Tuple<string, string, string>>();
    private static readonly AutoResetEvent _bridgeWake = new AutoResetEvent(false);
    private static int _bridgeWorkerStarted = 0;
    private static int _bridgeSentOk = 0;
    private static int _bridgeSentFail = 0;
    private static string _bridgeLastErr = "";
    private static int _chatmaSeq = 0;
    private static Process _proc = null;
    private static int _gen = 0;
    private static string _owner = "";
    private static string _spoof = "";
    private static string _readyJson = "";
    private static DateTime _startUtc = DateTime.MinValue;
    private static int _msgCount = 0;

    public static bool IsAlive() {
        lock (_lk) { return _proc != null && !_proc.HasExited; }
    }

    public static int ActivePid() {
        lock (_lk) { try { return (_proc != null && !_proc.HasExited) ? _proc.Id : 0; } catch { return 0; } }
    }

    public static string GetOwner() { lock (_lk) { return _owner; } }
    public static string GetSpoof() { lock (_lk) { return _spoof; } }
    public static string GetReadyJson() { lock (_lk) { return _readyJson; } }
    public static int GetMsgCount() { lock (_lk) { return _msgCount; } }

    public static int UptimeSec() {
        lock (_lk) {
            if (_proc == null || _proc.HasExited || _startUtc == DateTime.MinValue) return 0;
            return (int)Math.Max(0, (DateTime.UtcNow - _startUtc).TotalSeconds);
        }
    }

    public static string[] DrainFeed() {
        var list = new List<string>();
        string s;
        while (_feed.TryDequeue(out s)) list.Add(s);
        return list.ToArray();
    }

    public static string[] DrainStatus() {
        var list = new List<string>();
        string s;
        while (_statusQueue.TryDequeue(out s)) list.Add(s);
        return list.ToArray();
    }

    public static string[] GetRecent() {
        lock (_lk) { return _recent.ToArray(); }
    }

    public static bool Stop() {
        Process p = null;
        lock (_lk) {
            Interlocked.Increment(ref _gen);
            p = _proc;
            _proc = null;
            _owner = "";
            _spoof = "";
            _readyJson = "";
            _startUtc = DateTime.MinValue;
            _msgCount = 0;
            _recent.Clear();
        }
        string dump;
        while (_feed.TryDequeue(out dump)) {}
        while (_statusQueue.TryDequeue(out dump)) {}
        Tuple<string, string, string> bdump;
        while (_bridgeOutQueue.TryDequeue(out bdump)) {}
        _bridgeEchoMap.Clear();
        if (p == null) return false;
        bool wasAlive = false;
        try {
            if (!p.HasExited) {
                wasAlive = true;
                try { p.StandardInput.WriteLine("QUIT"); p.StandardInput.Flush(); } catch {}
                if (!p.WaitForExit(600)) {
                    try { p.Kill(); } catch {}
                }
            }
        } catch {}
        try { p.Dispose(); } catch {}
        return wasAlive;
    }

    public static string Start(string exePath, string targetUin, string spoofUin, bool allowSpawn, string candidateCsv, int timeoutMs) {
        Stop();
        int myGen;
        lock (_lk) { myGen = _gen; }

        Process p = null;
        string firstStatus = "";
        var readyEvt = new ManualResetEventSlim(false);
        string spArg = string.IsNullOrEmpty(spoofUin) ? "0" : spoofUin;
        string alArg = allowSpawn ? "1" : "0";
        string cArg = string.IsNullOrEmpty(candidateCsv) ? "" : (" \"" + candidateCsv.Replace("\"", "") + "\"");
        try {
            var psi = new ProcessStartInfo();
            psi.FileName = exePath;
            psi.WorkingDirectory = Path.GetDirectoryName(exePath);
            psi.Arguments = targetUin + " " + spArg + " " + alArg + cArg;
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.RedirectStandardInput = true;
            psi.RedirectStandardOutput = true;
            psi.StandardOutputEncoding = Encoding.UTF8;
            psi.RedirectStandardError = false;
            p = Process.Start(psi);

            var procRef = p;
            var drainThread = new Thread(() => {
                try {
                    string ln;
                    while ((ln = procRef.StandardOutput.ReadLine()) != null) {
                        if (!readyEvt.IsSet && (ln.StartsWith("READY ") || ln.StartsWith("ERR"))) {
                            firstStatus = ln;
                            readyEvt.Set();
                        } else if (ln.StartsWith("CHATMA_RES ")) {
                            string cj = ln.Substring(11).Trim();
                            foreach (var kv in _chatmaWaiters) {
                                if (cj.Contains("\"req_id\":\"" + kv.Key + "\"")) {
                                    kv.Value.Item2[0] = cj;
                                    try { kv.Value.Item1.Set(); } catch {}
                                    break;
                                }
                            }
                        } else if (ln.StartsWith("CHAT ")) {
                            string j = ln.Substring(5).Trim();
                            if (j.Length > 0 && !IsBridgeEchoJson(j)) {
                                bool activeForGen = false;
                                lock (_lk) {
                                    if (_gen == myGen) {
                                        activeForGen = true;
                                        _msgCount++;
                                        _recent.Add(j);
                                        if (_recent.Count > 15) _recent.RemoveAt(0);
                                    }
                                }
                                if (activeForGen) _feed.Enqueue(j);
                            }
                        } else if (ln.StartsWith("STATUS ")) {
                            string sj = ln.Substring(7).Trim();
                            bool activeForGen = false;
                            lock (_lk) {
                                if (_gen == myGen) {
                                    activeForGen = true;
                                    _readyJson = sj;
                                }
                            }
                            if (activeForGen && sj.Length > 0) _statusQueue.Enqueue(sj);
                        }
                    }
                } catch {}
                finally {
                    if (!readyEvt.IsSet) readyEvt.Set();
                }
            });
            drainThread.IsBackground = true;
            drainThread.Start();

            readyEvt.Wait(timeoutMs);
            if (firstStatus != null && firstStatus.StartsWith("READY ")) {
                string rj = firstStatus.Substring(6).Trim();
                bool keep = false;
                lock (_lk) {
                    if (_gen == myGen && !p.HasExited) {
                        _proc = p;
                        _owner = targetUin;
                        _spoof = spArg;
                        _readyJson = rj;
                        _startUtc = DateTime.UtcNow;
                        keep = true;
                    }
                }
                if (keep) return firstStatus;
            }
        } catch (Exception ex) {
            firstStatus = "ERR " + ex.Message;
        }
        try {
            if (p != null) {
                if (!p.HasExited) {
                    try { p.StandardInput.WriteLine("QUIT"); p.StandardInput.Flush(); } catch {}
                    if (!p.WaitForExit(300)) { try { p.Kill(); } catch {} }
                }
                p.Dispose();
            }
        } catch {}
        return string.IsNullOrEmpty(firstStatus) ? "ERR timeout" : firstStatus;
    }

    private static string NormEchoKey(string s) {
        if (string.IsNullOrEmpty(s)) return "";
        var sb = new StringBuilder(s.Length);
        bool prevSp = false;
        for (int i = 0; i < s.Length; i++) {
            char c = s[i];
            if (c == '#' && i + 1 < s.Length) {
                char nx = s[i + 1];
                if ((nx == 'c' || nx == 'C') && i + 7 < s.Length) { i += 7; continue; }
                if (nx == 'L' || nx == 'n' || nx == 'N' || nx == 'W' || nx == 'Y' || nx == 'R' || nx == 'G' || nx == 'B') { i++; continue; }
            }
            if (char.IsLetterOrDigit(c)) {
                sb.Append(char.ToLowerInvariant(c));
                prevSp = false;
            } else {
                if (!prevSp && sb.Length > 0) { sb.Append(' '); prevSp = true; }
            }
        }
        return sb.ToString().Trim();
    }

    private static string ExtractJsonContentField(string json) {
        if (string.IsNullOrEmpty(json)) return "";
        int idx = json.IndexOf("\"content\":\"", StringComparison.Ordinal);
        if (idx < 0) return "";
        int i = idx + 11;
        var sb = new StringBuilder();
        while (i < json.Length) {
            char c = json[i++];
            if (c == '\\' && i < json.Length) {
                char nx = json[i++];
                if (nx == '"' || nx == '\\' || nx == '/') sb.Append(nx);
                else if (nx == 'n' || nx == 'r' || nx == 't') sb.Append(' ');
                else sb.Append(nx);
            } else if (c == '"') {
                break;
            } else {
                sb.Append(c);
            }
        }
        return sb.ToString();
    }

    private static bool IsBridgeEchoJson(string json) {
        if (_bridgeEchoMap.IsEmpty) return false;
        string c = ExtractJsonContentField(json);
        if (string.IsNullOrEmpty(c)) return false;
        string k = NormEchoKey(c);
        if (k.Length == 0) return false;
        DateTime now = DateTime.UtcNow;
        DateTime ts;
        if (_bridgeEchoMap.TryGetValue(k, out ts) && (now - ts).TotalSeconds <= 18.0) {
            return true;
        }
        foreach (var kv in _bridgeEchoMap) {
            if ((now - kv.Value).TotalSeconds > 18.0) {
                DateTime dummy;
                _bridgeEchoMap.TryRemove(kv.Key, out dummy);
            } else if (kv.Key.Length >= 4 && (k == kv.Key || k.EndsWith(" " + kv.Key, StringComparison.Ordinal) || k.Contains(kv.Key) || (k.Length >= 8 && kv.Key.Contains(k)))) {
                return true;
            }
        }
        return false;
    }

    private static string SendWatcherCmdCore(string cmdVerb, string targetOwner, string spoofSrcUin, string chatText, int timeoutMs) {
        Process p = null;
        string curOwner = "";
        lock (_lk) {
            if (_proc != null && !_proc.HasExited) {
                p = _proc;
                curOwner = _owner;
            }
        }
        if (p == null || string.IsNullOrEmpty(curOwner)) return "";
        if (!string.IsNullOrEmpty(targetOwner) && !string.Equals(curOwner, targetOwner, StringComparison.OrdinalIgnoreCase)) {
            return "";
        }
        string reqId = "cm" + Interlocked.Increment(ref _chatmaSeq).ToString();
        var evt = new ManualResetEventSlim(false);
        var holder = new string[1] { "" };
        _chatmaWaiters[reqId] = Tuple.Create(evt, holder);
        try {
            string cleanTxt = (chatText ?? "").Replace('\r', ' ').Replace('\n', ' ').Trim();
            string src = string.IsNullOrEmpty(spoofSrcUin) ? "0" : spoofSrcUin;
            byte[] lineBytes = Encoding.UTF8.GetBytes(cmdVerb + " " + reqId + " " + src + " " + cleanTxt + "\n");
            lock (p) {
                p.StandardInput.BaseStream.Write(lineBytes, 0, lineBytes.Length);
                p.StandardInput.BaseStream.Flush();
            }
            evt.Wait(timeoutMs);
            return holder[0] ?? "";
        } catch {
            return "";
        } finally {
            Tuple<ManualResetEventSlim, string[]> removed;
            _chatmaWaiters.TryRemove(reqId, out removed);
            try { evt.Dispose(); } catch {}
        }
    }

    public static string SendChatmaViaWatcher(string targetOwner, string spoofSrcUin, string chatText, int timeoutMs) {
        return SendWatcherCmdCore("CHATMA", targetOwner, spoofSrcUin, chatText, timeoutMs);
    }

    public static string SendBridgeViaWatcher(string targetOwner, string spoofSrcUin, string chatText, int timeoutMs) {
        string k = NormEchoKey(chatText);
        if (k.Length > 0) _bridgeEchoMap[k] = DateTime.UtcNow;
        return SendWatcherCmdCore("BRIDGECHAT", targetOwner, spoofSrcUin, chatText, timeoutMs);
    }

    private static void EnsureBridgeWorker() {
        if (Interlocked.CompareExchange(ref _bridgeWorkerStarted, 1, 0) != 0) return;
        var t = new Thread(() => {
            while (true) {
                _bridgeWake.WaitOne(250);
                Tuple<string, string, string> item;
                while (_bridgeOutQueue.TryDequeue(out item)) {
                    if (item == null || string.IsNullOrEmpty(item.Item3)) continue;
                    string verb = string.IsNullOrEmpty(item.Item1) ? "BRIDGEBC" : item.Item1;
                    string res = SendWatcherCmdCore(verb, "", item.Item2, item.Item3, 10000);
                    if (!string.IsNullOrEmpty(res) && res.Contains("\"ok\":true")) {
                        Interlocked.Increment(ref _bridgeSentOk);
                    } else {
                        Interlocked.Increment(ref _bridgeSentFail);
                        _bridgeLastErr = string.IsNullOrEmpty(res) ? "timeout_or_watcher_dead" : res;
                    }
                    Thread.Sleep(110);
                }
            }
        });
        t.IsBackground = true;
        t.Start();
    }

    public static bool EnqueueBridgeChatEx(string cmdVerb, string spoofSrcUin, string payloadText, string plainEchoBody) {
        if (string.IsNullOrEmpty(payloadText) || !IsAlive()) return false;
        if (_bridgeOutQueue.Count >= 20) return false;
        string cleanTxt = payloadText.Replace('\r', ' ').Replace('\n', ' ').Trim();
        if (cleanTxt.Length == 0) return false;
        string k1 = NormEchoKey(cleanTxt);
        if (k1.Length > 0) _bridgeEchoMap[k1] = DateTime.UtcNow;
        string k2 = NormEchoKey(plainEchoBody);
        if (k2.Length > 0) _bridgeEchoMap[k2] = DateTime.UtcNow;
        EnsureBridgeWorker();
        string verb = string.IsNullOrEmpty(cmdVerb) ? "BRIDGEBC" : cmdVerb;
        _bridgeOutQueue.Enqueue(Tuple.Create(verb, string.IsNullOrEmpty(spoofSrcUin) ? "0" : spoofSrcUin, cleanTxt));
        _bridgeWake.Set();
        return true;
    }

    public static bool EnqueueBridgeChat(string spoofSrcUin, string chatText) {
        return EnqueueBridgeChatEx("BRIDGECHAT", spoofSrcUin, chatText, chatText);
    }

    public static void ResetBridgeState() {
        Tuple<string, string, string> dump;
        while (_bridgeOutQueue.TryDequeue(out dump)) {}
        _bridgeEchoMap.Clear();
        Interlocked.Exchange(ref _bridgeSentOk, 0);
        Interlocked.Exchange(ref _bridgeSentFail, 0);
        _bridgeLastErr = "";
    }

    public static string GetBridgeStatsJson() {
        string errEsc = (_bridgeLastErr ?? "").Replace("\\", "\\\\").Replace("\"", "'");
        return "{\"sent\":" + _bridgeSentOk + ",\"fail\":" + _bridgeSentFail + ",\"queued\":" + _bridgeOutQueue.Count + ",\"last_err\":\"" + errEsc + "\"}";
    }

    private static string QuoteCliArg(string s) {
        if (string.IsNullOrEmpty(s)) return "\"\"";
        var sb = new StringBuilder();
        sb.Append('"');
        int bs = 0;
        for (int i = 0; i < s.Length; i++) {
            char c = s[i];
            if (c == '\\') {
                bs++;
            } else if (c == '"') {
                sb.Append('\\', bs * 2 + 1);
                sb.Append('"');
                bs = 0;
            } else {
                if (bs > 0) { sb.Append('\\', bs); bs = 0; }
                sb.Append(c);
            }
        }
        if (bs > 0) sb.Append('\\', bs * 2);
        sb.Append('"');
        return sb.ToString();
    }

    public static string RunChatmaOneShot(string exePath, string targetUin, string spoofSrcUin, string chatText, int timeoutMs) {
        Process p = null;
        string resJson = "";
        var doneEvt = new ManualResetEventSlim(false);
        try {
            string sp = string.IsNullOrEmpty(spoofSrcUin) ? "0" : spoofSrcUin;
            string cleanTxt = (chatText ?? "").Replace('\r', ' ').Replace('\n', ' ').Trim();
            var psi = new ProcessStartInfo();
            psi.FileName = exePath;
            psi.WorkingDirectory = Path.GetDirectoryName(exePath);
            psi.Arguments = "--chatma " + targetUin + " " + sp + " " + QuoteCliArg(cleanTxt);
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.RedirectStandardOutput = true;
            psi.StandardOutputEncoding = Encoding.UTF8;
            psi.RedirectStandardError = false;
            p = Process.Start(psi);
            var rd = new Thread(() => {
                try {
                    string ln;
                    while ((ln = p.StandardOutput.ReadLine()) != null) {
                        if (ln.StartsWith("CHATMA_RES ")) {
                            resJson = ln.Substring(11).Trim();
                        }
                    }
                } catch {}
                finally { try { doneEvt.Set(); } catch {} }
            });
            rd.IsBackground = true;
            rd.Start();
            doneEvt.Wait(timeoutMs);
            try { if (!p.HasExited) p.Kill(); } catch {}
            doneEvt.Wait(300);
        } catch (Exception ex) {
            return "{\"ok\":false,\"error\":\"" + ex.Message.Replace("\"", "'") + "\"}";
        } finally {
            try { if (p != null) p.Dispose(); } catch {}
            try { doneEvt.Dispose(); } catch {}
        }
        return resJson;
    }
}

public static class MwAiChatHub {
    private sealed class HubSlot {
        public string Owner = "";
        public string Spoof = "0";
        public string Mode = "native";
        public string SendSpoof = "0";
        public Process Proc = null;
        public int Gen = 0;
        public DateTime StartUtc = DateTime.UtcNow;
        public int InCount = 0;
        public int OutOk = 0;
        public int OutFail = 0;
        public volatile bool Closed = false;
        public volatile bool Disconnected = false;
        public string LastReason = "";
        public readonly ConcurrentQueue<Tuple<string, string, string>> OutQ = new ConcurrentQueue<Tuple<string, string, string>>();
        public readonly AutoResetEvent OutWake = new AutoResetEvent(false);
        public readonly ConcurrentDictionary<string, Tuple<ManualResetEventSlim, string[]>> Waiters = new ConcurrentDictionary<string, Tuple<ManualResetEventSlim, string[]>>();
    }

    private static readonly object _lk = new object();
    private static readonly Dictionary<string, HubSlot> _slots = new Dictionary<string, HubSlot>(StringComparer.OrdinalIgnoreCase);
    private static readonly List<string> _order = new List<string>();
    private static readonly ConcurrentQueue<string> _inFeed = new ConcurrentQueue<string>();
    private static readonly ConcurrentQueue<string> _events = new ConcurrentQueue<string>();
    private static readonly ConcurrentDictionary<string, DateTime> _echoMap = new ConcurrentDictionary<string, DateTime>();
    private static int _seq = 0;
    private static int _reqSeq = 0;

    private static string NormEcho(string s) {
        if (string.IsNullOrEmpty(s)) return "";
        var sb = new StringBuilder(s.Length);
        bool prevSp = false;
        for (int i = 0; i < s.Length; i++) {
            char c = s[i];
            if (c == '#' && i + 1 < s.Length) {
                char nx = s[i + 1];
                if ((nx == 'c' || nx == 'C') && i + 7 < s.Length) { i += 7; continue; }
                if (nx == 'L' || nx == 'n' || nx == 'N' || nx == 'W' || nx == 'Y' || nx == 'R' || nx == 'G' || nx == 'B') { i++; continue; }
            }
            if (char.IsLetterOrDigit(c)) {
                sb.Append(char.ToLowerInvariant(c));
                prevSp = false;
            } else {
                if (!prevSp && sb.Length > 0) { sb.Append(' '); prevSp = true; }
            }
        }
        return sb.ToString().Trim();
    }

    private static string ExtractJsonStrField(string json, string fieldName) {
        if (string.IsNullOrEmpty(json)) return "";
        string pat = "\"" + fieldName + "\":\"";
        int idx = json.IndexOf(pat, StringComparison.Ordinal);
        if (idx < 0) return "";
        int i = idx + pat.Length;
        var sb = new StringBuilder();
        while (i < json.Length) {
            char c = json[i++];
            if (c == '\\' && i < json.Length) {
                char nx = json[i++];
                if (nx == '"' || nx == '\\' || nx == '/') sb.Append(nx);
                else if (nx == 'n' || nx == 'r' || nx == 't') sb.Append(' ');
                else sb.Append(nx);
            } else if (c == '"') break;
            else sb.Append(c);
        }
        return sb.ToString();
    }

    private static string ExtractOwnerFromReady(string readyJson, string fallback) {
        if (string.IsNullOrEmpty(readyJson)) return fallback;
        int idx = readyJson.IndexOf("\"owner\":", StringComparison.Ordinal);
        if (idx < 0) return fallback;
        int i = idx + 8;
        while (i < readyJson.Length && (readyJson[i] == ' ' || readyJson[i] == '"')) i++;
        var sb = new StringBuilder();
        while (i < readyJson.Length && char.IsDigit(readyJson[i])) sb.Append(readyJson[i++]);
        return sb.Length >= 5 ? sb.ToString() : fallback;
    }

    private static bool IsEchoJson(string json) {
        if (_echoMap.IsEmpty) return false;
        string c = ExtractJsonStrField(json, "content");
        if (string.IsNullOrEmpty(c)) return false;
        string k = NormEcho(c);
        if (k.Length == 0) return false;
        DateTime now = DateTime.UtcNow;
        DateTime ts;
        if (_echoMap.TryGetValue(k, out ts) && (now - ts).TotalSeconds <= 18.0) return true;
        foreach (var kv in _echoMap) {
            if ((now - kv.Value).TotalSeconds > 18.0) {
                DateTime dummy;
                _echoMap.TryRemove(kv.Key, out dummy);
            } else if (kv.Key.Length >= 4 && (k == kv.Key || k.EndsWith(" " + kv.Key, StringComparison.Ordinal) || k.Contains(kv.Key) || (k.Length >= 8 && kv.Key.Contains(k)))) {
                return true;
            }
        }
        return false;
    }

    private static void DisposeSlot(HubSlot slot) {
        if (slot == null) return;
        slot.Closed = true;
        try { slot.OutWake.Set(); } catch {}
        var p = slot.Proc;
        slot.Proc = null;
        if (p != null) {
            try {
                if (!p.HasExited) {
                    try { p.StandardInput.WriteLine("QUIT"); p.StandardInput.Flush(); } catch {}
                    if (!p.WaitForExit(500)) { try { p.Kill(); } catch {} }
                }
            } catch {}
            try { p.Dispose(); } catch {}
        }
        try { slot.OutWake.Dispose(); } catch {}
    }

    public static int CountAlive() {
        lock (_lk) {
            int n = 0;
            foreach (var kv in _slots) {
                if (kv.Value != null && !kv.Value.Closed && kv.Value.Proc != null && !kv.Value.Proc.HasExited) n++;
            }
            return n;
        }
    }

    public static bool HasOwner(string owner) {
        if (string.IsNullOrEmpty(owner)) return false;
        lock (_lk) {
            HubSlot s;
            return _slots.TryGetValue(owner, out s) && s != null && !s.Closed && s.Proc != null && !s.Proc.HasExited;
        }
    }

    public static string[] GetOwners() {
        lock (_lk) {
            var res = new List<string>();
            foreach (var k in _order) {
                HubSlot s;
                if (_slots.TryGetValue(k, out s) && s != null && !s.Closed && s.Proc != null && !s.Proc.HasExited) {
                    res.Add(k);
                }
            }
            return res.ToArray();
        }
    }

    public static string[] DrainFeed() {
        var list = new List<string>();
        string item;
        while (_inFeed.TryDequeue(out item)) list.Add(item);
        return list.ToArray();
    }

    public static string[] DrainEvents() {
        var list = new List<string>();
        string item;
        while (_events.TryDequeue(out item)) list.Add(item);
        return list.ToArray();
    }

    public static bool RemoveRoom(string owner) {
        if (string.IsNullOrEmpty(owner)) return false;
        HubSlot slot = null;
        lock (_lk) {
            if (_slots.TryGetValue(owner, out slot)) {
                _slots.Remove(owner);
                _order.RemoveAll(x => string.Equals(x, owner, StringComparison.OrdinalIgnoreCase));
            }
        }
        if (slot == null) return false;
        DisposeSlot(slot);
        return true;
    }

    public static int StopAll() {
        List<HubSlot> all;
        lock (_lk) {
            all = new List<HubSlot>(_slots.Values);
            _slots.Clear();
            _order.Clear();
        }
        string dump;
        while (_inFeed.TryDequeue(out dump)) {}
        while (_events.TryDequeue(out dump)) {}
        _echoMap.Clear();
        foreach (var s in all) DisposeSlot(s);
        return all.Count;
    }

    private static string SendOnSlot(HubSlot slot, string cmdVerb, string spoofSrcUin, string payloadText, int timeoutMs) {
        if (slot == null || slot.Closed || slot.Proc == null || slot.Proc.HasExited) return "";
        string reqId = "hb" + Interlocked.Increment(ref _reqSeq).ToString();
        var evt = new ManualResetEventSlim(false);
        var holder = new string[1] { "" };
        slot.Waiters[reqId] = Tuple.Create(evt, holder);
        try {
            string cleanTxt = (payloadText ?? "").Replace('\r', ' ').Replace('\n', ' ').Trim();
            string src = string.IsNullOrEmpty(spoofSrcUin) ? "0" : spoofSrcUin;
            byte[] lineBytes = Encoding.UTF8.GetBytes(cmdVerb + " " + reqId + " " + src + " " + cleanTxt + "\n");
            lock (slot.Proc) {
                slot.Proc.StandardInput.BaseStream.Write(lineBytes, 0, lineBytes.Length);
                slot.Proc.StandardInput.BaseStream.Flush();
            }
            evt.Wait(timeoutMs);
            return holder[0] ?? "";
        } catch {
            return "";
        } finally {
            Tuple<ManualResetEventSlim, string[]> rem;
            slot.Waiters.TryRemove(reqId, out rem);
            try { evt.Dispose(); } catch {}
        }
    }

    public static string AddRoom(string exePath, string targetOwner, string spoofUin, bool allowSpawn, string candidateCsv, string mode, string sendSpoof, int timeoutMs) {
        if (string.IsNullOrEmpty(targetOwner)) return "ERR empty_owner";
        lock (_lk) {
            HubSlot ex;
            if (_slots.TryGetValue(targetOwner, out ex) && ex != null && !ex.Closed && ex.Proc != null && !ex.Proc.HasExited) {
                ex.Mode = string.IsNullOrEmpty(mode) ? "native" : mode;
                ex.SendSpoof = string.IsNullOrEmpty(sendSpoof) ? targetOwner : sendSpoof;
                return "REUSED " + targetOwner;
            }
            // Prune dead slots before checking capacity (max 4 concurrent rooms)
            var dead = new List<string>();
            foreach (var kv in _slots) {
                if (kv.Value == null || kv.Value.Closed || kv.Value.Proc == null || kv.Value.Proc.HasExited) dead.Add(kv.Key);
            }
            foreach (var dk in dead) {
                HubSlot ds = _slots[dk];
                _slots.Remove(dk);
                _order.RemoveAll(x => string.Equals(x, dk, StringComparison.OrdinalIgnoreCase));
                DisposeSlot(ds);
            }
            if (_slots.Count >= 4) return "ERR max_4_rooms";
        }

        int myGen = Interlocked.Increment(ref _seq);
        var slot = new HubSlot();
        slot.Owner = targetOwner;
        slot.Spoof = string.IsNullOrEmpty(spoofUin) ? "0" : spoofUin;
        slot.Mode = string.IsNullOrEmpty(mode) ? "native" : mode;
        slot.SendSpoof = string.IsNullOrEmpty(sendSpoof) ? targetOwner : sendSpoof;
        slot.Gen = myGen;

        Process p = null;
        string firstStatus = "";
        var readyEvt = new ManualResetEventSlim(false);
        string alArg = allowSpawn ? "1" : "0";
        string cArg = string.IsNullOrEmpty(candidateCsv) ? "" : (" \"" + candidateCsv.Replace("\"", "") + "\"");
        try {
            var psi = new ProcessStartInfo();
            psi.FileName = exePath;
            psi.WorkingDirectory = Path.GetDirectoryName(exePath);
            psi.Arguments = targetOwner + " " + slot.Spoof + " " + alArg + cArg;
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.RedirectStandardInput = true;
            psi.RedirectStandardOutput = true;
            psi.StandardOutputEncoding = Encoding.UTF8;
            psi.RedirectStandardError = false;
            p = Process.Start(psi);
            slot.Proc = p;

            var drainThread = new Thread(() => {
                try {
                    string ln;
                    while ((ln = p.StandardOutput.ReadLine()) != null) {
                        if (!readyEvt.IsSet && (ln.StartsWith("READY ") || ln.StartsWith("ERR"))) {
                            firstStatus = ln;
                            if (ln.StartsWith("READY ")) {
                                string ro = ExtractOwnerFromReady(ln.Substring(6).Trim(), slot.Owner);
                                slot.Owner = ro;
                                if (string.IsNullOrEmpty(sendSpoof)) slot.SendSpoof = ro;
                            }
                            readyEvt.Set();
                        } else if (ln.StartsWith("CHATMA_RES ")) {
                            string cj = ln.Substring(11).Trim();
                            foreach (var kv in slot.Waiters) {
                                if (cj.Contains("\"req_id\":\"" + kv.Key + "\"")) {
                                    kv.Value.Item2[0] = cj;
                                    try { kv.Value.Item1.Set(); } catch {}
                                    break;
                                }
                            }
                        } else if (ln.StartsWith("STATUS ")) {
                            if (slot.Closed) break;
                            string sj = ln.Substring(7).Trim();
                            string evName = ExtractJsonStrField(sj, "event");
                            if (evName == "disconnected") {
                                if (!slot.Disconnected) {
                                    slot.Disconnected = true;
                                    slot.LastReason = ExtractJsonStrField(sj, "reason");
                                    _events.Enqueue(slot.Owner + "\tdisconnected\t" + slot.LastReason);
                                }
                            } else if (evName == "reconnected") {
                                if (slot.Disconnected) {
                                    slot.Disconnected = false;
                                    slot.LastReason = "";
                                    _events.Enqueue(slot.Owner + "\treconnected\t" + ExtractJsonStrField(sj, "endpoint"));
                                }
                            }
                        } else if (ln.StartsWith("CHAT ")) {
                            if (slot.Closed) break;
                            string j = ln.Substring(5).Trim();
                            if (j.Length > 0 && !IsEchoJson(j)) {
                                Interlocked.Increment(ref slot.InCount);
                                _inFeed.Enqueue(slot.Owner + "\t" + j);
                            }
                        }
                    }
                } catch {}
                finally {
                    if (!readyEvt.IsSet) readyEvt.Set();
                    if (firstStatus != null && firstStatus.StartsWith("READY ") && !slot.Closed && !slot.Disconnected) {
                        slot.Disconnected = true;
                        _events.Enqueue(slot.Owner + "\texited\tprocess_exited");
                    }
                }
            });
            drainThread.IsBackground = true;
            drainThread.Start();

            readyEvt.Wait(timeoutMs);
            if (firstStatus != null && firstStatus.StartsWith("READY ") && !p.HasExited) {
                var sendThread = new Thread(() => {
                    while (!slot.Closed && slot.Proc != null && !slot.Proc.HasExited) {
                        slot.OutWake.WaitOne(250);
                        Tuple<string, string, string> item;
                        while (!slot.Closed && slot.OutQ.TryDequeue(out item)) {
                            if (item == null || string.IsNullOrEmpty(item.Item3)) continue;
                            string r = SendOnSlot(slot, item.Item1, item.Item2, item.Item3, 10000);
                            if (!string.IsNullOrEmpty(r) && r.Contains("\"ok\":true")) {
                                Interlocked.Increment(ref slot.OutOk);
                                string dMode = ExtractJsonStrField(r, "delivery_mode");
                                if (string.Equals(dMode, "p2p", StringComparison.OrdinalIgnoreCase) && !string.Equals(slot.Mode, "p2p", StringComparison.OrdinalIgnoreCase)) {
                                    slot.Mode = "p2p";
                                    var mSrc = Regex.Match(r, "\"src_uin\"\\s*:\\s*\"?(\\d+)\"?");
                                    if (mSrc.Success && mSrc.Groups[1].Value.Length >= 5) {
                                        slot.SendSpoof = mSrc.Groups[1].Value;
                                    }
                                    _events.Enqueue(slot.Owner + "\tautofallback\tp2p:" + slot.SendSpoof);
                                }
                            } else {
                                Interlocked.Increment(ref slot.OutFail);
                                string errStr = ExtractJsonStrField(r, "error");
                                if (string.IsNullOrEmpty(errStr)) errStr = "send_failed_or_timeout";
                                _events.Enqueue(slot.Owner + "\tsendfail\t" + errStr);
                            }
                            Thread.Sleep(95);
                        }
                    }
                });
                sendThread.IsBackground = true;
                sendThread.Start();

                HubSlot oldSame = null;
                lock (_lk) {
                    if (_slots.TryGetValue(slot.Owner, out oldSame)) {
                        _slots[slot.Owner] = slot;
                    } else {
                        _slots[slot.Owner] = slot;
                        _order.Add(slot.Owner);
                    }
                }
                if (oldSame != null && oldSame != slot) DisposeSlot(oldSame);
                return "READY " + slot.Owner;
            }
        } catch (Exception ex) {
            firstStatus = "ERR " + ex.Message;
        }
        DisposeSlot(slot);
        return string.IsNullOrEmpty(firstStatus) ? "ERR timeout" : firstStatus;
    }

    public static int BroadcastSmart(string excludeOwner, string nativeTagged, string p2pPlain, string plainEchoBody) {
        string k1 = NormEcho(nativeTagged);
        if (k1.Length > 0) _echoMap[k1] = DateTime.UtcNow;
        string k2 = NormEcho(p2pPlain);
        if (k2.Length > 0) _echoMap[k2] = DateTime.UtcNow;
        string k3 = NormEcho(plainEchoBody);
        if (k3.Length > 0) _echoMap[k3] = DateTime.UtcNow;

        List<HubSlot> targets;
        lock (_lk) {
            targets = new List<HubSlot>(_slots.Values);
        }
        int sent = 0;
        foreach (var s in targets) {
            if (s == null || s.Closed || s.Proc == null || s.Proc.HasExited) continue;
            if (!string.IsNullOrEmpty(excludeOwner) && string.Equals(s.Owner, excludeOwner, StringComparison.OrdinalIgnoreCase)) continue;
            if (s.OutQ.Count >= 20) continue;
            bool isP2p = string.Equals(s.Mode, "p2p", StringComparison.OrdinalIgnoreCase);
            string verb = isP2p ? "BRIDGECHAT" : "BRIDGEBC";
            string payload = isP2p ? p2pPlain : nativeTagged;
            if (string.IsNullOrEmpty(payload)) continue;
            s.OutQ.Enqueue(Tuple.Create(verb, s.SendSpoof, payload));
            try { s.OutWake.Set(); } catch {}
            sent++;
        }
        return sent;
    }

    public static string GetStatusSummary() {
        lock (_lk) {
            var parts = new List<string>();
            foreach (var k in _order) {
                HubSlot s;
                if (!_slots.TryGetValue(k, out s) || s == null || s.Closed) continue;
                bool alive = (s.Proc != null && !s.Proc.HasExited);
                int up = (int)Math.Max(0, (DateTime.UtcNow - s.StartUtc).TotalSeconds);
                parts.Add(s.Owner + ":" + (alive ? "1" : "0") + ":" + up + ":" + s.InCount + ":" + s.OutOk + ":" + s.OutFail + ":" + s.Mode);
            }
            return string.Join("|", parts.ToArray());
        }
    }
}
'@
}

function Invoke-AiChatma([string]$rawArgs, [string]$rosterText = "", [hashtable]$recentMap = $null) {
    $cwExe = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_chatwatch.exe" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_chatwatch.exe" }
    if (-not (Test-Path $cwExe)) { $cwExe = "C:\Users\PC\Desktop\mw_bot_cpp\mw_chatwatch.exe" }
    if (-not (Test-Path $cwExe)) { return "Không tìm thấy mw_chatwatch.exe." }

    $raw = ([string]$rawArgs).Trim()
    if (-not $raw) {
        return "Dùng: /AI ?chatma <UID_mục_tiêu> <nội_dung> hoặc /AI ?chatma <UID_phòng> <UID_trong_phòng> <nội_dung> (tự bù ID ngắn, P2P không 1001)."
    }

    # Tach token theo khoang trang nhung giu nguyen noi dung chat UTF-8 goc (giong mw_bot_main.cpp:17543-17568)
    $mToks = [regex]::Matches($raw, '\S+')
    $toks = @($mToks | ForEach-Object { $_.Value })
    $targetUin = ""
    $spoofSrcUin = "0"
    $chatText = ""

    $activeWatchOwner = if ($script:AiChatResolvedOwner -match '^\d{5,10}$') { $script:AiChatResolvedOwner }
                        elseif ([MwAiChatWatchRunner]::IsAlive() -and [MwAiChatWatchRunner]::GetOwner() -match '^\d{5,10}$') { [MwAiChatWatchRunner]::GetOwner() }
                        elseif ([MwAiVoiceRunner]::IsAlive() -and [MwAiVoiceRunner]::GetOwner() -match '^\d{5,10}$') { [MwAiVoiceRunner]::GetOwner() }
                        else { "" }

    $normChatmaUid = {
        param([string]$u)
        $d = ($u -replace '\D', '')
        if (-not $d -or $d.Length -gt 12) { return "" }
        $v = [int64]0
        if (-not [int64]::TryParse($d, [ref]$v) -or $v -le 0) { return "" }
        if ($v -lt 1000000000L) { $v += 1000000000L }
        return [string]$v
    }

    $firstTok = $toks[0]
    if ($firstTok -match '^\d{4,12}$') {
        $targetUin = & $normChatmaUid $firstTok
        if ($toks.Count -lt 2) {
            return "Thiếu nội dung chat! Dùng: /AI ?chatma $targetUin <nội_dung>."
        }
        $textIdx = 1
        if ($toks.Count -ge 3 -and $toks[1] -match '^\d{4,12}$') {
            $spoofSrcUin = & $normChatmaUid $toks[1]
            $textIdx = 2
        }
        $startPos = $mToks[$textIdx].Index
        $chatText = $raw.Substring($startPos).Trim()
    } else {
        # Thu tim theo ten nguoi choi hoac tu dong dung phong dang xem (botmic/xemchat)
        $resFirst = Resolve-TargetUid $firstTok $rosterText $recentMap
        if ($resFirst -and $toks.Count -ge 2) {
            $targetUin = & $normChatmaUid $resFirst
            $textIdx = 1
            if ($toks.Count -ge 3 -and $toks[1] -match '^\d{4,12}$') {
                $spoofSrcUin = & $normChatmaUid $toks[1]
                $textIdx = 2
            }
            $chatText = $raw.Substring($mToks[$textIdx].Index).Trim()
        } elseif ($activeWatchOwner) {
            $targetUin = & $normChatmaUid $activeWatchOwner
            $spoofSrcUin = $targetUin
            $chatText = $raw
        } else {
            return "UID không hợp lệ! Dùng: /AI ?chatma <UID_mục_tiêu> <nội_dung> hoặc /AI ?chatma <UID_phòng> <UID_trong_phòng> <nội_dung>."
        }
    }

    if (-not $chatText) { return "Thiếu nội dung chat!" }
    if ($spoofSrcUin -eq "0") { $spoofSrcUin = $targetUin }

    # Thu gui nhanh (~25ms) qua socket watcher dang ket noi dung phong truoc; khong trung thi chay one-shot P2P no-1001
    $resJson = ""
    if ([MwAiChatWatchRunner]::IsAlive()) {
        $cwRawOwn = [MwAiChatWatchRunner]::GetOwner()
        $cwResOwn = $script:AiChatResolvedOwner
        if (($cwResOwn -and $cwResOwn -eq $targetUin) -or ($cwRawOwn -and (& $normChatmaUid $cwRawOwn) -eq $targetUin)) {
            $resJson = [MwAiChatWatchRunner]::SendChatmaViaWatcher($cwRawOwn, $spoofSrcUin, $chatText, 5000)
        }
    }
    if (-not $resJson) {
        $resJson = [MwAiChatWatchRunner]::RunChatmaOneShot($cwExe, $targetUin, $spoofSrcUin, $chatText, 12000)
    }
    if (-not $resJson) {
        return "ChatMa không 1001 thất bại: timeout kết nối relay P2P."
    }
    try {
        $rj = $resJson | ConvertFrom-Json
        if ($rj -and $rj.ok -eq $true) {
            $rOwn = [string]$rj.room
            $rSrc = [string]$rj.src_uin
            $rNet = [string]$rj.net_ms
            $rAck = [string]$rj.ack_ms
            $rBot = [string]$rj.bot_uin
            $srcNick = Resolve-ShortNick $rSrc $recentMap
            $srcLbl = if ($srcNick -and $srcNick -ne $rSrc) { "$srcNick($rSrc)" } else { $rSrc }
            $txtShow = if ($chatText.Length -gt 60) { $chatText.Substring(0, 57) + "..." } else { $chatText }
            return "[ChatMa P2P] Phòng $rOwn | Danh nghĩa: $srcLbl | Nội dung: $txtShow | Net: ${rNet}ms | ACK: ${rAck}ms | Bot: $rBot"
        }
        $errStr = if ($rj -and $rj.error) { [string]$rj.error } else { "unknown_error" }
        if ($errStr -eq "cloud_room_not_supported") {
            return "Phòng Cloud GS không hỗ trợ ?chatma không 1001 (chỉ phòng P2P mới dùng được)."
        }
        return "ChatMa không 1001 thất bại: $errStr"
    } catch {
        return "ChatMa không 1001 thất bại: $resJson"
    }
}

$script:AiChatPairedWithMic = $false
$script:AiChatResolvedOwner = ""
$script:AiChatBridgeOn = $false
$script:AiChatBridgeTarget = ""
$script:AiChatBridgeTargets = @()
$script:AiChatBridgeMeta = @{}
$script:AiChatBridgeSpoof = ""
$script:AiChatBridgeMode = "native"
$script:AiChatBridgeDedup = @{}
$script:AiChatBridgeLocalEcho = @{}
$script:AiChatHubColors = @("#cfacc15", "#c4ade80", "#cf472b6", "#cc084fc")

function Sync-LuaChatBridgeFlag([bool]$on) {
    try {
        $flag = if ($on) { "true" } else { "false" }
        $null = Invoke-IpcEval "_G._mw_chat_bridge_on = $flag; return 'BRIDGE_' .. tostring(_G._mw_chat_bridge_on)"
    } catch {}
}

function Get-ShortBridgeRoomLabel([string]$ownerUid, [hashtable]$recentMap = $null) {
    $nk = ""
    try {
        $nk = Resolve-ShortNick $ownerUid $recentMap
        if ($nk -eq $ownerUid) { $nk = "" }
    } catch {}
    $nk = ($nk -replace '#c[0-9a-fA-F]{6}', '' -replace '#[A-Za-z]', '' -replace '[\r\n\t\u2060\(\)\[\]]', '').Trim()
    if ($nk.Length -gt 10) { $nk = $nk.Substring(0, 10).Trim() }
    if ($nk) { return $nk }
    if ($ownerUid.Length -ge 4) { return $ownerUid.Substring($ownerUid.Length - 4) }
    return $ownerUid
}

function Refresh-AiChatBridgeMeta([hashtable]$recentMap = $null) {
    $owners = @([MwAiChatHub]::GetOwners())
    $script:AiChatBridgeTargets = $owners
    $script:AiChatBridgeOn = ($owners.Count -gt 0)
    $script:AiChatBridgeTarget = if ($owners.Count -gt 0) { [string]$owners[0] } else { "" }
    $idx = 0
    foreach ($ow in $owners) {
        $col = $script:AiChatHubColors[$idx % $script:AiChatHubColors.Count]
        $lbl = if ($script:AiChatBridgeMeta.ContainsKey($ow) -and $script:AiChatBridgeMeta[$ow].label) {
            [string]$script:AiChatBridgeMeta[$ow].label
        } else {
            Get-ShortBridgeRoomLabel $ow $recentMap
        }
        $script:AiChatBridgeMeta[$ow] = @{ idx = ($idx + 1); color = $col; label = $lbl }
        $idx++
    }
    Sync-LuaChatBridgeFlag $script:AiChatBridgeOn
}

function Stop-AiBotchat {
    $script:AiChatPairedWithMic = $false
    $script:AiChatResolvedOwner = ""
    $r = [MwAiChatWatchRunner]::Stop()
    if ($script:AiActiveWatch -and $script:AiActiveWatch.mode -eq "botchat") {
        $script:AiActiveWatch = $null
        Save-AiRoles
    }
    Update-AiLiveHudOverlay $true
    return $r
}

function Stop-AiChatBridge([bool]$keepWatcher = $false, [string]$onlyRoom = "") {
    if ($onlyRoom -and $onlyRoom -match '(\d{4,12})') {
        $d = $Matches[1]
        $v = [int64]$d
        if ($v -lt 1000000000L) { $v += 1000000000L }
        $remUid = [string]$v
        $okRem = [MwAiChatHub]::RemoveRoom($remUid)
        Clear-AiRoomAlertState $remUid
        Refresh-AiChatBridgeMeta $RecentPlayers
        if ($script:AiChatBridgeTargets.Count -gt 0) {
            $script:AiActiveWatch = @{ mode = "noichat"; targets = @($script:AiChatBridgeTargets); target = $script:AiChatBridgeTargets[0]; bridgeMode = $script:AiChatBridgeMode; isDe = $true; vol = [int]$script:AiBotmicVol }
        } elseif ($script:AiActiveWatch -and $script:AiActiveWatch.mode -eq "noichat") {
            $script:AiActiveWatch = $null
        }
        Save-AiRoles
        Update-AiLiveHudOverlay $true
        if ($okRem) {
            $leftTxt = if ($script:AiChatBridgeTargets.Count -gt 0) { " (còn nối: $($script:AiChatBridgeTargets -join ', '))" } else { " (đã tắt hết cầu chat)" }
            return "Đã ngắt nối chat phòng $remUid$leftTxt."
        }
        return "Phòng $remUid hiện không có trong danh sách nối chat."
    }

    $oldList = @([MwAiChatHub]::GetOwners())
    $stoppedCnt = [MwAiChatHub]::StopAll()
    Clear-AiRoomAlertState ""
    $wasOn = ($script:AiChatBridgeOn -or $stoppedCnt -gt 0)
    $script:AiChatBridgeOn = $false
    $script:AiChatBridgeTarget = ""
    $script:AiChatBridgeTargets = @()
    $script:AiChatBridgeMeta.Clear()
    $script:AiChatBridgeSpoof = ""
    $script:AiChatBridgeDedup.Clear()
    $script:AiChatBridgeLocalEcho.Clear()
    Sync-LuaChatBridgeFlag $false
    [MwAiChatWatchRunner]::ResetBridgeState()
    if ($script:AiActiveWatch -and $script:AiActiveWatch.mode -eq "noichat") {
        $script:AiActiveWatch = $null
        Save-AiRoles
    }
    Update-AiLiveHudOverlay $true
    if ($wasOn) {
        $lblList = if ($oldList.Count -gt 0) { ($oldList -join ", ") } else { "các phòng" }
        return "Đã ngắt nối chat 2 chiều ($lblList)."
    }
    return "Hiện chưa bật nối chat 2 chiều nào."
}

function Get-AiChatBridgeStatus {
    $sum = [MwAiChatHub]::GetStatusSummary()
    if (-not $sum) {
        return "Nối chat đang TẮT. Dùng: /AI noichat <UID1> [UID2] [UID3] (nối tối đa 4 phòng cùng lúc) hoặc /AI noichat them <UID>."
    }
    $segs = New-Object System.Collections.Generic.List[string]
    $idx = 1
    foreach ($p in ($sum -split '\|')) {
        $f = $p -split ':'
        if ($f.Length -ge 7) {
            $ow = $f[0]; $al = ($f[1] -eq '1'); $up = $f[2]; $inC = $f[3]; $okC = $f[4]; $flC = $f[5]; $md = $f[6]
            $lbl = if ($script:AiChatBridgeMeta.ContainsKey($ow)) { $script:AiChatBridgeMeta[$ow].label } else { $ow }
            $st = if ($al) { "sống ${up}s" } else { "mất" }
            $segs.Add("P${idx}(${lbl}/${ow}: $st, vào=$inC, ra=$okC/$flC, $md)")
            $idx++
        }
    }
    return "[NỐI CHAT $($segs.Count) PHÒNG] " + ($segs -join " | ")
}

function Resolve-BridgeRoomLaunchSpec([string]$tgtUid, [string]$rosterText, [hashtable]$recentMap) {
    $normUid = {
        param([string]$u)
        $d = ($u -replace '\D', '')
        if (-not $d -or $d.Length -gt 12) { return "" }
        $v = [int64]0
        if (-not [int64]::TryParse($d, [ref]$v) -or $v -le 0) { return "" }
        if ($v -lt 1000000000L) { $v += 1000000000L }
        return [string]$v
    }
    $roomOwner = $tgtUid
    $rid = ""
    $roomPlayers = New-Object System.Collections.Generic.List[string]
    try {
        $reqLine = (@{ cmd = "query_uid"; uin = [int64]$tgtUid } | ConvertTo-Json -Compress) + "`n"
        $ir = Invoke-IpcJsonLine $reqLine 3000
        if ($ir -and $ir.ok -and $ir.room -and $ir.room.room_id) {
            $rid = [string]$ir.room.room_id
            if ($rid -match '^(\d{5,10})_') { $roomOwner = & $normUid $Matches[1] }
            elseif ($rid -match '^\d{5,10}$') { $roomOwner = & $normUid $rid }
            if ($ir.room.players) {
                foreach ($rp in @($ir.room.players)) {
                    $ru = if ($null -ne $rp.uin) { [string]$rp.uin } else { [string]$rp }
                    if ($ru -match '^\d{4,12}$') {
                        $nru = & $normUid $ru
                        if ($nru -and (-not $roomPlayers.Contains($nru))) { $roomPlayers.Add($nru) }
                    }
                }
            }
        } else {
            $hInfo = Resolve-HeadlessUidInfo $tgtUid
            if ($hInfo -and $hInfo.ok) {
                if ($hInfo.room_id) { $rid = [string]$hInfo.room_id }
                if ($hInfo.room_owner) { $roomOwner = & $normUid ([string]$hInfo.room_owner) }
                foreach ($rp in @($hInfo.players)) {
                    $nru = & $normUid ([string]$rp.uin)
                    if ($nru -and (-not $roomPlayers.Contains($nru))) { $roomPlayers.Add($nru) }
                }
            }
        }
    } catch {}

    $selfA = Normalize-MwUid $OwnerUin
    $selfB = Normalize-MwUid $script:LocalClientUin
    $spoofUin = "0"
    if ($tgtUid -ne $roomOwner -and $tgtUid -ne $selfA -and $tgtUid -ne $selfB) { $spoofUin = $tgtUid }
    if ($spoofUin -eq "0") {
        foreach ($pu in $roomPlayers) {
            if ($pu -ne $roomOwner -and $pu -ne $selfA -and $pu -ne $selfB) { $spoofUin = $pu; break }
        }
    }
    $cands = New-Object System.Collections.Generic.List[string]
    foreach ($pu in $roomPlayers) {
        if ($pu -ne $roomOwner -and $pu -ne $selfA -and $pu -ne $selfB -and $pu -ne $spoofUin -and (-not $cands.Contains($pu))) { $cands.Add($pu) }
    }
    if ($cands.Count -eq 0 -and $spoofUin -ne "0") { $cands.Add($spoofUin) }
    return @{ owner = $roomOwner; spoof = $spoofUin; cands = ($cands -join ","); rid = $rid }
}

function Start-AiChatBridge([string]$rawTarget = "", [string]$rawModeOrFlag = "", [string]$rosterText = "", [hashtable]$recentMap = $null) {
    $cwExe = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_chatwatch.exe" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_chatwatch.exe" }
    if (-not (Test-Path $cwExe)) { $cwExe = "C:\Users\PC\Desktop\mw_bot_cpp\mw_chatwatch.exe" }
    if (-not (Test-Path $cwExe)) { return "Không tìm thấy mw_chatwatch.exe." }

    $normBridgeUid = {
        param([string]$u)
        $d = ($u -replace '\D', '')
        if (-not $d -or $d.Length -gt 12) { return "" }
        $v = [int64]0
        if (-not [int64]::TryParse($d, [ref]$v) -or $v -le 0) { return "" }
        if ($v -lt 1000000000L) { $v += 1000000000L }
        return [string]$v
    }

    $live = Get-LocalLiveVoiceInfo
    $localHost = if ($live.hostUin) { & $normBridgeUid $live.hostUin } elseif ($script:RoomOwner -match '^\d{4,12}$') { & $normBridgeUid $script:RoomOwner } else { "" }
    $myOwnUid = & $normBridgeUid (Get-ActiveOwnerUin)

    $appendMode = ($rawModeOrFlag -eq "add")
    $useMode = "native"
    $explicitSendSpoof = ""
    if ($rawModeOrFlag -eq "p2p") { $useMode = "p2p" }

    $tRaw = ([string]$rawTarget).Trim().Trim("'", '"', '.', ',', '!', '?')
    if ($tRaw -match '(?i)(?:^|\s)(?:them|thêm|add|\+)(?=\s+|$)') {
        if ($tRaw -match '(?i)^(?:them|thêm|add)\s+(.+)$') {
            $appendMode = $true
            $tRaw = $Matches[1].Trim()
        }
    }
    if ($tRaw -match '(?i)(?:^|\s)spoof=(\d{4,12})(?=\s|$)') {
        $useMode = "p2p"
        $explicitSendSpoof = & $normBridgeUid $Matches[1]
        $tRaw = ($tRaw -replace '(?i)(?:^|\s)spoof=\d{4,12}(?=\s|$)', ' ').Trim()
    }
    if ($tRaw -match '(?i)(?:^|\s)p2p(?=\s|$)') {
        $useMode = "p2p"
        $tRaw = ($tRaw -replace '(?i)(?:^|\s)p2p(?=\s|$)', ' ').Trim()
    }

    $tNorm = (Remove-Diacritics $tRaw.ToLower()).Trim()
    $tNormClean = ($tNorm -replace '^(?:tu\s*day\s*)?(?:toi|den|sang|qua|voi|vao)\s+', '' -replace '\s+(?:2\s*ben(?:\s*2)?\s*chat\s*nhau|chat\s*nhau|2\s*chieu|cung\s*luc|duoc\s*khong|dc\s*khong|di|nha|nhe)\s*$', '').Trim()
    $tClean = ($tRaw -replace '(?i)^(?:từ\s*đây\s*|tu\s*day\s*)?(?:tới|đến|sang|qua|với|vào|toi|den|voi|vao)\s+', '' -replace '(?i)\s+(?:2\s*bên(?:\s*2)?\s*chat\s*nhau|2\s*ben(?:\s*2)?\s*chat\s*nhau|chat\s*nhau|2\s*chiều|2\s*chieu|cùng\s*lúc|cung\s*luc|đi|nha|nhé|di|nhe)\s*$', '').Trim()

    $targetList = New-Object System.Collections.Generic.List[string]
    if (-not $tNormClean -or $tNormClean -match '^(?:dang\s*xem|hien\s*tai|phong\s*dang\s*nghe|phong\s*kia)$') {
        $fallbackTgt = ""
        if ($script:AiChatResolvedOwner -match '^\d{5,12}$') { $fallbackTgt = & $normBridgeUid $script:AiChatResolvedOwner }
        elseif ([MwAiChatWatchRunner]::IsAlive() -and [MwAiChatWatchRunner]::GetOwner() -match '^\d{5,12}$') { $fallbackTgt = & $normBridgeUid ([MwAiChatWatchRunner]::GetOwner()) }
        elseif ([MwAiVoiceRunner]::IsAlive() -and [MwAiVoiceRunner]::GetOwner() -match '^\d{5,12}$') { $fallbackTgt = & $normBridgeUid ([MwAiVoiceRunner]::GetOwner()) }
        elseif ($myOwnUid -and $localHost -and $myOwnUid -ne $localHost) { $fallbackTgt = $myOwnUid }
        if ($fallbackTgt) { $targetList.Add($fallbackTgt) }
        else { return "Chưa rõ phòng cần nối chat! Dùng: /AI noichat <UID1> [UID2] [UID3] (hỗ trợ tối đa 4 phòng cùng lúc)." }
    } elseif ($tNormClean -match '^(?:map\s*(?:cua\s*)?(?:toi|minh|em|anh)|phong\s*(?:cua\s*)?(?:toi|minh|em|anh)|nha\s*(?:toi|minh))$') {
        if ($myOwnUid -and $myOwnUid -ne $localHost) { $targetList.Add($myOwnUid) }
        else { return "Bạn đang đứng sẵn trong map của mình ($myOwnUid) rồi! Hãy gõ: /AI noichat <UID1> [UID2]." }
    } else {
        # Tach nhieu phong cung luc: "1048147115 1095204804", "1048147115, 1095204804", "1048147115 va 1095204804"
        $rawToks = @($tClean -split '[\s,;|+]+' | Where-Object {
            $_ -and $_ -notmatch '^(?i)(?:map|phòng|phong|tới|đến|với|và|va|toi|den|voi|cùng|cung|lúc|luc|2|3|4)$'
        })
        foreach ($tk in $rawToks) {
            if ($targetList.Count -ge 4) { break }
            $candUid = ""
            if ($tk -match '^\d{4,12}$') {
                $candUid = & $normBridgeUid $tk
            } else {
                $rTk = Resolve-TargetUid $tk $rosterText $recentMap
                if ($rTk) { $candUid = & $normBridgeUid $rTk }
            }
            if ($candUid -match '^\d{5,12}$' -and $candUid -ne $localHost -and (-not $targetList.Contains($candUid))) {
                $targetList.Add($candUid)
            }
        }
    }

    if ($targetList.Count -eq 0) {
        return "Không tìm thấy phòng hợp lệ trong '$rawTarget'. Dùng: /AI noichat <UID1> [UID2] [UID3]."
    }

    # Phan giai chu phong thuc cho tung UID dich
    $specs = New-Object System.Collections.Generic.List[hashtable]
    $resolvedOwnersWanted = New-Object System.Collections.Generic.HashSet[string]
    foreach ($tu in $targetList) {
        $sp = Resolve-BridgeRoomLaunchSpec $tu $rosterText $recentMap
        if ($localHost -and $sp.owner -eq $localHost) { continue }
        if ($resolvedOwnersWanted.Add($sp.owner)) { $specs.Add($sp) }
    }
    if ($specs.Count -eq 0) {
        return "Các UID vừa nhập đều là chính phòng hiện tại ($localHost) nên không thể tự nối!"
    }

    # Neu KHONG phai che do 'them', dong cac phong cu khong nam trong danh sach moi (giu nguyen phong trung de khong dut ket noi!)
    if (-not $appendMode) {
        foreach ($oldOw in @([MwAiChatHub]::GetOwners())) {
            if (-not $resolvedOwnersWanted.Contains($oldOw)) {
                $null = [MwAiChatHub]::RemoveRoom($oldOw)
            }
        }
    }

    $okList = New-Object System.Collections.Generic.List[string]
    $failList = New-Object System.Collections.Generic.List[string]
    foreach ($sp in $specs) {
        $sendSp = if ($explicitSendSpoof) { $explicitSendSpoof } elseif ($sp.spoof -and $sp.spoof -ne "0") { $sp.spoof } else { $sp.owner }
        $st = [MwAiChatHub]::AddRoom($cwExe, $sp.owner, $sp.spoof, $true, $sp.cands, $useMode, $sendSp, 15000)
        if (-not ($st -and ($st.StartsWith("READY ") -or $st.StartsWith("REUSED ")))) {
            Start-Sleep -Milliseconds 350
            $st = [MwAiChatHub]::AddRoom($cwExe, $sp.owner, $sp.spoof, $true, $sp.cands, $useMode, $sendSp, 15000)
        }
        if ($st -and ($st.StartsWith("READY ") -or $st.StartsWith("REUSED "))) {
            $actualOwn = $st.Substring($st.IndexOf(' ') + 1).Trim()
            $okList.Add($actualOwn)
            $null = Write-BridgeLog "[AI-CHATBRIDGE] HUB_ADD $st mode=$useMode local=$localHost"
        } else {
            $errVn = Format-ChatWatchErrorVn $st
            $failList.Add("$($sp.owner) ($errVn)")
            $null = Write-BridgeLog "[AI-CHATBRIDGE] HUB_FAIL owner=$($sp.owner) err=$st"
        }
    }

    $script:AiChatBridgeMode = $useMode
    $script:AiChatBridgeSpoof = $explicitSendSpoof
    Refresh-AiChatBridgeMeta $recentMap

    if ($script:AiChatBridgeTargets.Count -eq 0) {
        return "Không nối được chat phòng nào: $($failList -join '; ')."
    }

    $script:AiActiveWatch = @{
        mode       = "noichat"
        targets    = @($script:AiChatBridgeTargets)
        target     = [string]$script:AiChatBridgeTargets[0]
        spoof      = $explicitSendSpoof
        bridgeMode = $useMode
        isDe       = $true
        vol        = [int]$script:AiBotmicVol
    }
    Save-AiRoles
    Update-AiLiveHudOverlay $true

    $activeDesc = @()
    foreach ($ow in $script:AiChatBridgeTargets) {
        $m = $script:AiChatBridgeMeta[$ow]
        $activeDesc += "P$($m.idx):$($m.label)($ow)"
    }
    $failSuffix = if ($failList.Count -gt 0) { " | Lỗi: $($failList -join ', ')" } else { "" }
    return "Đã nối chat $($script:AiChatBridgeTargets.Count) phòng: $($activeDesc -join ' + ')$failSuffix (thêm: /AI noichat them <UID> | tắt: /AI tat noi chat)."
}

function Forward-LocalChatToRemoteBridge([string]$senderUin, [string]$senderNick, [string]$rawTxt) {
    if (-not $script:AiChatBridgeOn) { return }
    if ([MwAiChatHub]::CountAlive() -le 0) { return }
    $txt = (([string]$rawTxt) -replace '[\u2060\r\n\t]', ' ' -replace '\s+', ' ').Trim()
    if (-not $txt) { return }
    if ($txt -match '^(?i)(?:/ai\b|!ai\b|\?ai\b|\?(?:chatma|noichat|noimic|noi4map|loatong|phatmic|botmic|botchat)\b)') { return }
    if ($txt -match '^(?i)(?:\(Phòng kia\)|\(Phong kia\)|\(P\d+:|\(P\.|\[(?:Bên kia|Ben kia|Nối|Noi|Chat|CHAT|MIC|LOA|Vệ sĩ AI|ChatMa|Ho so|Dang nhap|Thong so|Acc trung|SOI|MXH|IG|TikTok|Discord|HƯỚNG DẪN|NỐI CHAT|NỐI MIC|PHÁT LOA|CHỈ NGHE|THÔNG BÁO|THONG BAO|CẢNH BÁO|CANH BAO|LỆNH|BUFF|SPAWN|PHẠT|CẤP ROLE))') { return }
    if ($txt -match '^(?i)(?:Hai~|Ehehe~|Đã nối chat|Đã nối mic|Đã ngắt nối|Dùng:\s*/AI|Chưa rõ phòng|Hiện chưa bật|Phòng Cloud GS không hỗ trợ|ChatMa không 1001)') { return }

    $nowUtc = [DateTime]::UtcNow
    $normTxt = Get-GuardNormalizedText $txt
    if (-not $normTxt) { $normTxt = $txt.ToLower() }

    if ($script:AiChatBridgeLocalEcho.Count -gt 120) {
        foreach ($ek in @($script:AiChatBridgeLocalEcho.Keys)) {
            if (($nowUtc - $script:AiChatBridgeLocalEcho[$ek]).TotalSeconds -gt 20.0) { $script:AiChatBridgeLocalEcho.Remove($ek) }
        }
    }
    foreach ($ek in @($script:AiChatBridgeLocalEcho.Keys)) {
        if (($nowUtc - $script:AiChatBridgeLocalEcho[$ek]).TotalSeconds -le 15.0) {
            if ($normTxt -eq $ek) { return }
        }
    }

    if ($script:AiChatBridgeDedup.Count -gt 150) {
        foreach ($dk in @($script:AiChatBridgeDedup.Keys)) {
            if (($nowUtc - $script:AiChatBridgeDedup[$dk]).TotalSeconds -gt 30.0) { $script:AiChatBridgeDedup.Remove($dk) }
        }
    }
    $dedupKey = "$senderUin|$normTxt"
    if ($script:AiChatBridgeDedup.ContainsKey($dedupKey) -and ($nowUtc - $script:AiChatBridgeDedup[$dedupKey]).TotalSeconds -lt 2.5) {
        return
    }
    $script:AiChatBridgeDedup[$dedupKey] = $nowUtc

    $nickClean = (([string]$senderNick) -replace '[\r\n\t\u2060]', '' -replace '#c[0-9a-fA-F]{6}', '' -replace '#[A-Za-z]', '').Trim()
    if (-not $nickClean) {
        $nickClean = if ($senderUin) { Resolve-ShortNick $senderUin $RecentPlayers } else { "Khách" }
    }
    if ($nickClean.Length -gt 22) { $nickClean = $nickClean.Substring(0, 22) }
    $bodyClean = ($txt -replace '#c[0-9a-fA-F]{6}', '' -replace '#[A-Za-z]', '').Trim()
    if (-not $bodyClean) { return }
    if ($bodyClean.Length -gt 120) { $bodyClean = $bodyClean.Substring(0, 117) + "..." }

    $colonC = [Text.Encoding]::UTF8.GetString([byte[]]@(0xEF,0xBC,0x9A))
    $tagA = if ($script:AiChatBridgeTargets.Count -ge 2) {
        $locLbl = if ($script:RoomOwner) { Get-ShortBridgeRoomLabel $script:RoomOwner $RecentPlayers } else { "Chính" }
        "(P.$locLbl)"
    } else {
        "(Phòng kia)"
    }
    $nativeMsg = "#cfacc15$tagA #c38bdf8" + $nickClean + "#n" + $colonC + "#n#cffffff" + $bodyClean
    $p2pMsg = "$tagA ${nickClean}: $bodyClean"
    $sentN = [MwAiChatHub]::BroadcastSmart("", $nativeMsg, $p2pMsg, "$nickClean $bodyClean")
    if ($sentN -gt 0) {
        $null = Write-BridgeLog "[AI-CHATBRIDGE A->ALL($sentN)] ${nickClean}($senderUin): $bodyClean"
    }
}

function Drain-AiChatHubToClient {
    if (-not $script:AiChatBridgeOn) { return }
    $hubItems = [MwAiChatHub]::DrainFeed()
    if (-not $hubItems -or $hubItems.Count -eq 0) { return }

    $curLocalHost = Normalize-MwUid ([string]$script:RoomOwner)
    $liveLocalHost = ""
    try { $lvNow = Get-LocalLiveVoiceInfo; if ($lvNow -and $lvNow.hostUin) { $liveLocalHost = Normalize-MwUid ([string]$lvNow.hostUin) } } catch {}

    $nowDedup = [DateTime]::UtcNow
    $multiRoom = ($script:AiChatBridgeTargets.Count -ge 2)
    $colonB = [Text.Encoding]::UTF8.GetString([byte[]]@(0xEF,0xBC,0x9A))
    $sentThisTick = 0

    foreach ($rawEntry in $hubItems) {
        $tab = $rawEntry.IndexOf("`t")
        if ($tab -le 0) { continue }
        $srcRoom = $rawEntry.Substring(0, $tab)
        $rawJ = $rawEntry.Substring($tab + 1)
        if (($curLocalHost -and $srcRoom -eq $curLocalHost) -or ($liveLocalHost -and $srcRoom -eq $liveLocalHost)) {
            $null = [MwAiChatHub]::RemoveRoom($srcRoom)
            Refresh-AiChatBridgeMeta $RecentPlayers
            $null = Write-BridgeLog "[AI-CHATBRIDGE-GUARD] Auto-removed self-room $srcRoom from hub."
            continue
        }
        try {
            $cm = $rawJ | ConvertFrom-Json
            $cUin = if ($null -ne $cm.uin -and [int64]$cm.uin -gt 0) { [string]$cm.uin } else { "" }
            if (-not $cUin) { continue } # Chi lay chat nguoi choi that (bo qua sys_msg/broadcast/echo)
            $cSpk = (([string]$cm.speaker) -replace '#c[0-9a-fA-F]{6}', '' -replace '#[A-Za-z]', '' -replace '[\r\n\t\u2060]', '').Trim()
            $cTxt = (([string]$cm.content) -replace '#c[0-9a-fA-F]{6}', '' -replace '#[A-Za-z]', '' -replace '[\r\n\t\u2060]', ' ').Trim()
            if (-not $cTxt) { continue }
            if ($cTxt -match '^(?i)(?:\(Phòng kia\)|\(Phong kia\)|\(P\d+:|\(P\.|\[(?:Nối|Noi|Bên kia|Ben kia)\b)') { continue }
            $cNormLoop = Get-GuardNormalizedText $cTxt
            if (-not $cNormLoop) { continue }
            $usrKey = "HUB|$cUin|$cNormLoop"
            if ($script:AiChatWatchDedup.ContainsKey($usrKey) -and ($nowDedup - $script:AiChatWatchDedup[$usrKey]).TotalSeconds -lt 3.0) { continue }
            $script:AiChatWatchDedup[$usrKey] = $nowDedup
            if ($sentThisTick -ge 8) { break }
            if (-not $cSpk) { $cSpk = "UID_$cUin" }
            if ($cTxt.Length -gt 130) { $cTxt = $cTxt.Substring(0, 127) + "..." }

            $meta = if ($script:AiChatBridgeMeta.ContainsKey($srcRoom)) { $script:AiChatBridgeMeta[$srcRoom] } else { @{ idx = 1; color = "#cfacc15"; label = $srcRoom } }
            $badgeColor = [string]$meta.color
            $badgeTxt = if ($multiRoom) { "(P$($meta.idx):$($meta.label))" } else { "(Phòng kia)" }

            $script:AiChatBridgeLocalEcho[$cNormLoop] = $nowDedup
            $ecFull = Get-GuardNormalizedText "$cSpk $cTxt"
            if ($ecFull) { $script:AiChatBridgeLocalEcho[$ecFull] = $nowDedup }

            $nativeLine = "${badgeColor}${badgeTxt} #c38bdf8" + $cSpk + "#n" + $colonB + "#n#cffffff" + $cTxt
            $rRaw = Send-RawRoomChat $nativeLine
            if (-not $rRaw -or -not $rRaw.ok -or $rRaw.result -eq 'NO_CHAT_API') {
                $null = Send-YellowRoomChat "$badgeTxt ${cSpk}: $cTxt"
            }
            # Chuyen tiep luon sang cac phong khac trong hub (full mesh B <-> C <-> A!)
            if ($multiRoom) {
                $p2pMesh = "$badgeTxt ${cSpk}: $cTxt"
                $null = [MwAiChatHub]::BroadcastSmart($srcRoom, $nativeLine, $p2pMesh, "$cSpk $cTxt")
            }
            $null = Write-BridgeLog "[AI-CHATBRIDGE $srcRoom->ROOM$(if($multiRoom){'+MESH'}else{''})] ${cSpk}($cUin): $cTxt"
            $sentThisTick++
            Start-Sleep -Milliseconds 65
        } catch {}
    }
}

function Format-ChatWatchErrorVn([string]$rawErr) {
    $e = ($rawErr -replace '^ERR\s*', '').Trim()
    if ($e -match 'proxy_failed_0x22') { return "relay từ chối 0x22 (chủ phòng chưa mở relay P2P hoặc phòng Cloud ẩn)" }
    if ($e -match 'room_full') { return "phòng đang đầy" }
    if ($e -match 'wrong_or_missing_password') { return "phòng khóa mật khẩu" }
    if ($e -match 'phong_an_hoac_khong_cong_khai_3') { return "phòng ẩn/riêng tư" }
    if ($e -match 'blacklisted_0x138c') { return "bị blacklist phòng" }
    if ($e -match 'mid_join_disabled_0x138c') { return "phòng khóa vào giữa trận" }
    if ($e -match 'room_closed_0x138c') { return "phòng đã đóng" }
    if ($e -match 'raknet_rep1_failed') { return "mạng chặn UDP relay RakNet" }
    if ($e -match 'server_disconnected_silent') { return "chủ phòng chặn kết nối ẩn (gõ kèm 'spawn' ở cuối để vào bằng bot tàng hình)" }
    return $e
}

function Start-AiBotchat([string]$rawTarget, [string]$rawSpoof = "", [bool]$isDe = $true, [bool]$allowSpawn = $false, [string]$rosterText = "", [hashtable]$recentMap = $null, [bool]$pairedFromMic = $false, [string[]]$extraUins = @()) {
    $cwExe = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_chatwatch.exe" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_chatwatch.exe" }
    if (-not (Test-Path $cwExe)) { $cwExe = "C:\Users\PC\Desktop\mw_bot_cpp\mw_chatwatch.exe" }
    if (-not (Test-Path $cwExe)) { return "Không tìm thấy mw_chatwatch.exe." }

    $live = Get-LocalLiveVoiceInfo
    $tClean = ([string]$rawTarget).Trim().Trim("'", '"', '.', ',', '!', '?')
    $tCleanNorm = (Remove-Diacritics $tClean.ToLower()).Trim()
    if ($tCleanNorm -match '^(?:(?:phong\s*)?(?:dong(?:\s*nhat)?|full(?:\s*slot)?|day(?:\s*slot|\s*nguoi)?))$') {
        return (Start-AiConnectFullRoom "both" $true $rosterText $recentMap)
    }
    $tgtUid = ""
    if (-not $tClean -or $tClean -match '^(?i)(?:here|nay|phong\s*nay|hien\s*tai|vao|phong)$') {
        if ($live.hostUin) { $tgtUid = $live.hostUin }
        elseif ($script:RoomOwner -match '^\d{5,}$') { $tgtUid = $script:RoomOwner }
        else { return "Chưa rõ phòng cần đọc chat. Gõ: /AI ?botchat de <UID hoặc tên> [UID đè]." }
    } else {
        $tgtUid = Resolve-TargetUid $tClean $rosterText $recentMap
        if (-not $tgtUid -and $tClean -match '(\d{5,10})') { $tgtUid = Normalize-MwUid $Matches[1] }
    }
    if (-not ($tgtUid -match '^\d{5,10}$')) {
        return "Không tìm thấy người chơi hoặc UID '$rawTarget'."
    }

    $rid = ""
    $roomOwner = $tgtUid
    $roomPlayers = New-Object System.Collections.Generic.List[string]
    try {
        $reqLine = (@{ cmd = "query_uid"; uin = [int64]$tgtUid } | ConvertTo-Json -Compress) + "`n"
        $ir = Invoke-IpcJsonLine $reqLine 3500
        if ($ir -and $ir.ok -and $ir.room -and $ir.room.room_id) {
            $rid = [string]$ir.room.room_id
            if ($rid -match '^(\d{5,10})_') { $roomOwner = Normalize-MwUid $Matches[1] }
            elseif ($rid -match '^\d{5,10}$') { $roomOwner = Normalize-MwUid $rid }
            if ($ir.room.players) {
                foreach ($rp in @($ir.room.players)) {
                    $ru = if ($null -ne $rp.uin) { [string]$rp.uin } else { [string]$rp }
                    if ($ru -match '^\d{5,10}$') {
                        $nru = Normalize-MwUid $ru
                        if ($nru -and (-not $roomPlayers.Contains($nru))) { $roomPlayers.Add($nru) }
                    }
                }
            }
        } else {
            $hInfo = Resolve-HeadlessUidInfo $tgtUid
            if ($hInfo -and $hInfo.ok) {
                if ($hInfo.room_id) { $rid = [string]$hInfo.room_id }
                if ($hInfo.room_owner) { $roomOwner = Normalize-MwUid ([string]$hInfo.room_owner) }
                foreach ($rp in @($hInfo.players)) {
                    $nru = Normalize-MwUid ([string]$rp.uin)
                    if ($nru -and (-not $roomPlayers.Contains($nru))) { $roomPlayers.Add($nru) }
                }
            }
        }
    } catch {}

    $inLocal = ($live.hostUin -and ($live.hostUin -eq $roomOwner -or $live.hostUin -eq $tgtUid -or $live.players.Contains($tgtUid) -or $live.players.Contains($roomOwner)))
    if ($inLocal) {
        if ($live.hostUin) { $roomOwner = $live.hostUin }
        if ($pairedFromMic) { return "ERR_PAIRED:đang ở sẵn phòng $roomOwner" }
        return "Phòng $roomOwner là phòng hiện tại của bạn nên không cần bot đọc chat tự lặp lại khung chat."
    }

    $selfA = Normalize-MwUid $OwnerUin
    $selfB = Normalize-MwUid $script:LocalClientUin

    $spoofUin = "0"
    if ($rawSpoof) {
        $sp = Resolve-TargetUid $rawSpoof $rosterText $recentMap
        if (-not $sp -and $rawSpoof -match '(\d{5,10})') { $sp = Normalize-MwUid $Matches[1] }
        if ($sp -match '^\d{5,10}$') { $spoofUin = $sp }
    }
    if ($isDe -and $spoofUin -eq "0") {
        if ($tgtUid -ne $roomOwner -and $tgtUid -ne $selfA -and $tgtUid -ne $selfB) {
            $spoofUin = $tgtUid
        }
        if ($spoofUin -eq "0") {
            foreach ($pu in $roomPlayers) {
                if ($pu -ne $roomOwner -and $pu -ne $selfA -and $pu -ne $selfB) {
                    $spoofUin = $pu
                    break
                }
            }
        }
        if ($spoofUin -eq "0") {
            # Quet nhanh YouMe 2s de tim 1 UID khach that dang trong phong (dung de de RakNetGUID doc chat!)
            $vExe = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_voice.exe" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_voice.exe" }
            if (Test-Path $vExe) {
                $roomKey = if ($rid -match '^(\d+)_(.+)$') { Get-Md5HexLower $rid } elseif ($rid) { $rid } else { $roomOwner }
                $cid = if ($inLocal -and $live.channelId -like '*_229546948ed9bc3008943cfed67b91e7') { $live.channelId } else { "${roomKey}_229546948ed9bc3008943cfed67b91e7" }
                $rndScan = Get-MwSignedVoiceUin $cid "ai_scan" (Get-Random -Minimum 0 -Maximum 8)
                $scanOut = [MwAiVoiceRunner]::ScanChannel($vExe, $cid, $rndScan, 1, 7000)
                if ($scanOut) {
                    foreach ($m in [regex]::Matches($scanOut, '"uid"\s*:\s*"(\d{5,10})"')) {
                        $cu = Normalize-MwUid $m.Groups[1].Value
                        $cuNum = [int64]$cu
                        if ($cu -and $cu -ne $roomOwner -and $cu -ne $selfA -and $cu -ne $selfB -and ($cuNum -lt 1338000000 -or $cuNum -gt 1339999999)) {
                            $spoofUin = $cu
                            break
                        }
                    }
                }
            }
        }
    }

    $candSet = New-Object System.Collections.Generic.List[string]
    # Xep cac khach KHAC $spoofUin len truoc de kick mo slot KHONG da chinh UID botmic dang de!
    foreach ($eu in @($extraUins) + @($roomPlayers)) {
        $neu = Normalize-MwUid ([string]$eu)
        if ($neu -match '^\d{5,10}$' -and $neu -ne $roomOwner -and $neu -ne $selfA -and $neu -ne $selfB -and $neu -ne $spoofUin -and (-not $candSet.Contains($neu))) {
            $candSet.Add($neu)
        }
    }
    if ($candSet.Count -eq 0 -and $spoofUin -match '^\d{5,10}$' -and $spoofUin -ne $roomOwner -and $spoofUin -ne $selfA -and $spoofUin -ne $selfB) {
        $candSet.Add($spoofUin)
    }
    $candCsv = ($candSet -join ",")
    $stLine = [MwAiChatWatchRunner]::Start($cwExe, $roomOwner, $spoofUin, $allowSpawn, $candCsv, 15000)
    if ($stLine -and $stLine.StartsWith("READY ")) {
        $script:AiChatPairedWithMic = $pairedFromMic
        $boundUin = $spoofUin
        $resOwner = $roomOwner
        $isDeBound = $false
        $isSilent = $true
        try {
            $rj = ($stLine.Substring(6).Trim()) | ConvertFrom-Json
            if ($rj.owner) { $resOwner = [string]$rj.owner }
            if ($rj.bot_uin) { $boundUin = [string]$rj.bot_uin }
            if ($null -ne $rj.de) { $isDeBound = [bool]$rj.de }
            if ($null -ne $rj.silent) { $isSilent = [bool]$rj.silent }
        } catch {}
        $script:AiChatResolvedOwner = $resOwner
        $slotVictim = ""
        try {
            $rj2 = ($stLine.Substring(6).Trim()) | ConvertFrom-Json
            if ($rj2.opened_slot_victim -and [int64]$rj2.opened_slot_victim -gt 1000) {
                $slotVictim = [string]$rj2.opened_slot_victim
            }
        } catch {}
        $slotTxt = if ($slotVictim) { " • đã kick mở slot $slotVictim" } else { "" }
        $modeBase = if ($isDeBound) { "đè UID $boundUin" } elseif ($isSilent) { "relay ẩn UID $boundUin" } else { "bot tàng hình UID $boundUin" }
        $modeDesc = "$modeBase$slotTxt"
        if ($pairedFromMic) {
            return "OK_PAIRED:$modeDesc"
        }
        $script:AiVoiceRoomPlayersCache = @($roomPlayers)
        $null = Show-AiBotmicDetailCard $recentMap
        $script:AiActiveWatch = @{ mode = "botchat"; target = $resOwner; isDe = $isDe; vol = [int]$script:AiBotmicVol }
        Save-AiRoles
        return "Hai~ Em đã bật bot đọc chat phòng $resOwner ($modeDesc) — hiện đủ thông tin 1 lần đầu, từ giờ chỉ đổ tin chat mới nha~ Gõ /AI tat botchat để tắt."
    }
    $vnErr = Format-ChatWatchErrorVn $stLine
    if ($pairedFromMic) {
        return "ERR_PAIRED:$vnErr"
    }
    return "Không kết nối được bot đọc chat phòng $roomOwner ($vnErr)."
}

function Drain-AiBotmicLiveAlerts {
    if (-not $script:AiChatBoardAutoOn) { return }
    if (-not [MwAiVoiceRunner]::IsAlive()) { return }
    $mJson = [MwAiVoiceRunner]::GetMembersJson()
    if (-not $mJson -or (-not $mJson.StartsWith('['))) { return }
    try {
        $mArr = $mJson | ConvertFrom-Json
        $own = [MwAiVoiceRunner]::GetOwner()
        foreach ($vm in @($mArr)) {
            if (-not $vm -or -not $vm.uid) { continue }
            $vu = Normalize-MwUid ([string]$vm.uid)
            if (-not ($vu -match '^\d{5,10}$')) { continue }
            $vNum = [int64]$vu
            if ($vNum -ge 1338100000 -and $vNum -le 1338999999) { continue }
            $curState = if ([int]$vm.talk -eq 1) { 2 } elseif ([int]$vm.mic -eq 1) { 1 } else { 0 }
            $prevState = if ($script:AiVoiceLastMicMap.ContainsKey($vu)) { [int]$script:AiVoiceLastMicMap[$vu] } else { -1 }
            $script:AiVoiceLastMicMap[$vu] = $curState
            if ($prevState -ge 0 -and $curState -ne $prevState) {
                if ($curState -gt 0 -and $prevState -eq 0) {
                    $nm = Resolve-ShortNick $vu $RecentPlayers
                    $lbl = if ($curState -eq 2) { "đang nói" } else { "vừa bật mic" }
                    $null = Send-YellowRoomChat "[MIC $own] $nm($vu) $lbl"
                } elseif ($curState -eq 0 -and $prevState -gt 0) {
                    $nm = Resolve-ShortNick $vu $RecentPlayers
                    $null = Send-YellowRoomChat "[MIC $own] $nm($vu) vừa tắt mic"
                }
            }
        }
    } catch {}
}

$script:AiRoomAlertLast = @{}
$script:AiRoomClosedStrikes = @{}
$script:AiRoomClosedNotified = @{}
$script:AiRoomProbeNextUtc = [DateTime]::MinValue
$script:AiRoomProbeCursor = 0

function Clear-AiRoomAlertState([string]$roomUid = "") {
    if ($roomUid) {
        if ($script:AiRoomClosedStrikes.ContainsKey($roomUid)) { $script:AiRoomClosedStrikes.Remove($roomUid) }
        if ($script:AiRoomClosedNotified.ContainsKey($roomUid)) { $script:AiRoomClosedNotified.Remove($roomUid) }
        foreach ($ak in @($script:AiRoomAlertLast.Keys)) {
            if ($ak -like "*|$roomUid|*") { $script:AiRoomAlertLast.Remove($ak) }
        }
    } else {
        $script:AiRoomClosedStrikes.Clear()
        $script:AiRoomClosedNotified.Clear()
        $script:AiRoomAlertLast.Clear()
        $script:AiRoomProbeCursor = 0
    }
}

function Format-BridgeDropReasonVn([string]$reason) {
    $r = ([string]$reason).Trim()
    if (-not $r -or $r -eq "disconnected") { return "ngắt kết nối khỏi phòng" }
    if ($r -match 'room_closed|0x138c|proxy_failed_0x22') { return "phòng đã đóng hoặc chủ phòng thoát" }
    if ($r -match 'timeout|relay_stale|idle') { return "mất tín hiệu / phòng không phản hồi" }
    if ($r -match 'kick|blacklist') { return "bị đá khỏi phòng" }
    if ($r -match 'process_exited|exited') { return "kênh kết nối vừa tự ngắt" }
    return (Format-ChatWatchErrorVn $r)
}

function Test-RemoteRoomClosedNow([string]$ownerUid) {
    if (-not ($ownerUid -match '^\d{5,10}$')) { return $null }
    try {
        $req = (@{ cmd = "query_uid"; uin = [int64]$ownerUid } | ConvertTo-Json -Compress) + "`n"
        $ir = Invoke-IpcJsonLine $req 1500
        if ($ir -and $ir.ok) {
            $isOff = ($ir.friend_info -and $null -ne $ir.friend_info.online -and $ir.friend_info.online -eq $false)
            $rState = if ($ir.room -and $ir.room.state) { [string]$ir.room.state } else { "" }
            $rId = if ($ir.room -and $ir.room.room_id) { [string]$ir.room.room_id } else { "" }
            if ($isOff -or (-not $rId) -or ($rState -and $rState -ne "ingame")) {
                return $true
            }
            if ($rState -eq "ingame" -and $rId) { return $false }
            return $null
        }
        $hInfo = Resolve-HeadlessUidInfo $ownerUid $true
        if ($hInfo -and $hInfo.ok) {
            if ($hInfo.online -eq $false -or (-not $hInfo.room_id) -or ($hInfo.room_state -and $hInfo.room_state -ne "ingame")) {
                return $true
            }
            if ($hInfo.room_state -eq "ingame" -and $hInfo.room_id) { return $false }
        }
    } catch {}
    return $null
}

function Drain-AiBridgeHealthAlerts {
    $nowA = [DateTime]::UtcNow
    $canEmit = {
        param([string]$k, [double]$cdSec)
        if ($script:AiRoomAlertLast.ContainsKey($k) -and ($nowA - $script:AiRoomAlertLast[$k]).TotalSeconds -lt $cdSec) { return $false }
        $script:AiRoomAlertLast[$k] = $nowA
        return $true
    }
    $fmtRoomTag = {
        param([string]$ow)
        $nm = if ($script:AiChatBridgeMeta.ContainsKey($ow) -and $script:AiChatBridgeMeta[$ow].label) {
            [string]$script:AiChatBridgeMeta[$ow].label
        } else {
            Get-ShortBridgeRoomLabel $ow $RecentPlayers
        }
        if ($nm -and $nm -ne $ow) { return "$nm($ow)" }
        return $ow
    }

    # 1) Su kien ngat / noi lai tu MwAiChatHub (mw_chatwatch.exe)
    $chatEvs = [MwAiChatHub]::DrainEvents()
    foreach ($evRaw in @($chatEvs)) {
        $ep = $evRaw -split "`t", 3
        if ($ep.Length -lt 2) { continue }
        $ow = $ep[0]; $evType = $ep[1]; $reason = if ($ep.Length -ge 3) { $ep[2] } else { "" }
        $rLbl = & $fmtRoomTag $ow
        if ($evType -eq "disconnected" -or $evType -eq "exited") {
            if (& $canEmit "chat|$ow|drop" 12.0) {
                $closedNow = Test-RemoteRoomClosedNow $ow
                $why = if ($closedNow -eq $true) {
                    $script:AiRoomClosedNotified[$ow] = $true
                    "phòng đã TẮT / chủ phòng đã thoát"
                } else {
                    Format-BridgeDropReasonVn $reason
                }
                $msg = "[THÔNG BÁO NỐI CHAT] Phòng $rLbl vừa NGẮT ($why). Đang thử nối lại — gỡ hẳn: /AI tat chat $ow."
                $null = Send-YellowRoomChat $msg
                Write-BridgeLog "[AI-ALERT-CHAT] DROP $ow type=$evType reason=$reason closed=$closedNow"
            }
        } elseif ($evType -eq "reconnected") {
            $script:AiRoomClosedStrikes[$ow] = 0
            if ($script:AiRoomClosedNotified.ContainsKey($ow)) { $script:AiRoomClosedNotified.Remove($ow) }
            if (& $canEmit "chat|$ow|reconn" 10.0) {
                $msg = "[THÔNG BÁO NỐI CHAT] Phòng $rLbl đã KẾT NỐI LẠI thành công."
                $null = Send-YellowRoomChat $msg
                Write-BridgeLog "[AI-ALERT-CHAT] RECONNECTED $ow ep=$reason"
            }
        } elseif ($evType -eq "autofallback") {
            if (& $canEmit "chat|$ow|autofallback" 30.0) {
                Write-BridgeLog "[AI-CHATBRIDGE] AUTO_FALLBACK room=$ow -> $reason"
            }
        } elseif ($evType -eq "sendfail") {
            if (& $canEmit "chat|$ow|sendfail" 20.0) {
                Write-BridgeLog "[AI-ALERT-CHAT] SEND_FAIL $ow reason=$reason"
                if ($reason -match 'no_chat_echo_4011|room_full') {
                    $whySend = if ($reason -match 'room_full') { "phòng Cloud đang đầy nên bot nháy chat chưa chen vào được" } else { "phòng kia chặn/bỏ qua gói tin chat ẩn (cần vào bằng bot tàng hình hoặc phòng tắt chặn)" }
                    $null = Send-YellowRoomChat "[THÔNG BÁO NỐI CHAT] Tin gửi sang phòng $rLbl chưa hiện bên đó ($whySend)."
                }
            }
        }
    }

    # 2) Su kien ngat duong tieng tu MwAiVoiceHub (mw_voice_relay.exe)
    $voiceEvs = [MwAiVoiceHub]::DrainEvents()
    foreach ($veRaw in @($voiceEvs)) {
        $vp = $veRaw -split "`t", 3
        if ($vp.Length -lt 2) { continue }
        $vKey = $vp[0]; $vSide = $vp[1]; $vReason = if ($vp.Length -ge 3) { $vp[2] } else { "" }
        $sideVn = if ($vSide -eq "relay") { "đường phát" } elseif ($vSide -eq "listen") { "đường nghe" } else { $vSide }
        if ($vKey -eq "LOCAL") {
            if (& $canEmit "voice|LOCAL|drop" 15.0) {
                $msg = "[THÔNG BÁO MIC] Kênh thoại phòng hiện tại vừa ngắt ($sideVn), AI sẽ tự nối lại..."
                $null = Send-YellowRoomChat $msg
                Write-BridgeLog "[AI-ALERT-MIC] DROP LOCAL side=$vSide reason=$vReason"
            }
        } else {
            if (& $canEmit "voice|$vKey|drop" 12.0) {
                $rLbl = & $fmtRoomTag $vKey
                $closedNow = Test-RemoteRoomClosedNow $vKey
                $why = if ($closedNow -eq $true) {
                    $script:AiRoomClosedNotified[$vKey] = $true
                    "phòng đã TẮT / chủ phòng thoát"
                } else {
                    "$sideVn bị ngắt"
                }
                $msg = "[THÔNG BÁO MIC] Phòng $rLbl vừa NGẮT tiếng ($why). Gỡ riêng: /AI tat noi $vKey."
                $null = Send-YellowRoomChat $msg
                Write-BridgeLog "[AI-ALERT-MIC] DROP $vKey side=$vSide reason=$vReason closed=$closedNow"
            }
        }
    }

    # 3) Watchdog kiem tra chu phong ngoai co dong/thoat phong hay khong (quay vong 1 phong / 5s -> nhe, 0 lag)
    if ($nowA -lt $script:AiRoomProbeNextUtc) { return }
    $chatOwners = @([MwAiChatHub]::GetOwners())
    $voiceOwners = @([MwAiVoiceHub]::GetRemoteOwners())
    $allWatch = New-Object System.Collections.Generic.List[string]
    foreach ($co in $chatOwners)  { if ($co -and (-not $allWatch.Contains($co))) { $allWatch.Add($co) } }
    foreach ($vo in $voiceOwners) { if ($vo -and (-not $allWatch.Contains($vo))) { $allWatch.Add($vo) } }
    if ($allWatch.Count -eq 0) {
        $script:AiRoomProbeNextUtc = $nowA.AddSeconds(5.0)
        return
    }
    $script:AiRoomProbeNextUtc = $nowA.AddSeconds(5.0)
    $idxP = $script:AiRoomProbeCursor % $allWatch.Count
    $script:AiRoomProbeCursor = ($idxP + 1) % 100000
    $probeOw = $allWatch[$idxP]

    $isClosed = Test-RemoteRoomClosedNow $probeOw
    if ($isClosed -eq $true) {
        $stCnt = if ($script:AiRoomClosedStrikes.ContainsKey($probeOw)) { [int]$script:AiRoomClosedStrikes[$probeOw] + 1 } else { 1 }
        $script:AiRoomClosedStrikes[$probeOw] = $stCnt
        if ($stCnt -ge 2 -and (-not $script:AiRoomClosedNotified.ContainsKey($probeOw))) {
            $script:AiRoomClosedNotified[$probeOw] = $true
            $hasC = ($chatOwners -contains $probeOw)
            $hasV = ($voiceOwners -contains $probeOw)
            $vModeTag = if ([MwAiVoiceHub]::IsSpeakOnly()) { "loa tổng" } elseif ([MwAiVoiceHub]::IsListenOnly()) { "nghe 1 chiều" } else { "nối mic" }
            $kindTag = if ($hasC -and $hasV) { "$vModeTag + nối chat" } elseif ($hasV) { $vModeTag } else { "nối chat" }
            $rLbl = & $fmtRoomTag $probeOw
            $offCmd = if ($hasC -and $hasV) { "/AI tat chat $probeOw và /AI tat noi $probeOw" } elseif ($hasV) { "/AI tat noi $probeOw" } else { "/AI tat chat $probeOw" }
            $msg = "[THÔNG BÁO PHÒNG] Phòng $rLbl ($kindTag) vừa TẮT / chủ phòng đã thoát! Gỡ: $offCmd."
            $null = Send-YellowRoomChat $msg
            Write-BridgeLog "[AI-ALERT-CLOSED] $probeOw ($kindTag) strikes=$stCnt"
        }
    } elseif ($isClosed -eq $false) {
        $script:AiRoomClosedStrikes[$probeOw] = 0
        if ($script:AiRoomClosedNotified.ContainsKey($probeOw)) {
            $script:AiRoomClosedNotified.Remove($probeOw)
            $rLbl = & $fmtRoomTag $probeOw
            if (& $canEmit "room|$probeOw|reopen" 15.0) {
                $null = Send-YellowRoomChat "[THÔNG BÁO PHÒNG] Phòng $rLbl đã hoạt động trở lại."
                Write-BridgeLog "[AI-ALERT-REOPEN] $probeOw"
            }
        }
    }
}

function Drain-AiBotchatToClient {
    Drain-AiChatHubToClient
    Drain-AiBridgeHealthAlerts
    Drain-AiBotmicLiveAlerts
    # Dinh ky 22s cap nhat lai bang trang thai loa + mic + chat len khung chat phong (de lien tuc trong chat)
    if ($script:AiChatBoardAutoOn -and ([MwAiVoiceRunner]::IsAlive() -or [MwAiChatWatchRunner]::IsAlive())) {
        $nowB = [DateTime]::UtcNow
        if (($nowB - $script:AiChatBoardLastPushUtc).TotalSeconds -ge $script:AiChatBoardIntervalSec) {
            $null = Show-AiBotmicDetailCard $RecentPlayers
        }
    }
    # Xuat su kien trang thai tu mw_chatwatch.exe (mo slot / noi lai / mat ket noi) thang len chat phong
    $stItems = [MwAiChatWatchRunner]::DrainStatus()
    if ($stItems -and $stItems.Count -gt 0) {
        $ownSt = if ($script:AiChatResolvedOwner) { $script:AiChatResolvedOwner } else { [MwAiChatWatchRunner]::GetOwner() }
        foreach ($sRaw in $stItems) {
            try {
                $sj = $sRaw | ConvertFrom-Json
                if ($sj.event -eq "slot_opened") {
                    $null = Send-YellowRoomChat "[CHAT $ownSt] Phòng đầy -> đã kick mở slot UID $($sj.victim), đang nối đọc chat..."
                } elseif ($sj.event -eq "disconnected") {
                    $whySingle = Format-BridgeDropReasonVn ([string]$sj.reason)
                    $null = Send-YellowRoomChat "[THÔNG BÁO ĐỌC CHAT] Phòng $ownSt vừa NGẮT ($whySingle). Đang thử nối lại..."
                } elseif ($sj.event -eq "reconnected") {
                    $null = Send-YellowRoomChat "[CHAT $ownSt] Bot đọc chat đã nối lại (relay $($sj.endpoint))."
                }
            } catch {}
        }
    }
    if (-not [MwAiChatWatchRunner]::IsAlive()) { return }
    $items = [MwAiChatWatchRunner]::DrainFeed()
    if (-not $items -or $items.Count -eq 0) { return }
    $ownTag = if ($script:AiChatResolvedOwner) { $script:AiChatResolvedOwner } else { [MwAiChatWatchRunner]::GetOwner() }
    $curLocalHost = Normalize-MwUid ([string]$script:RoomOwner)
    $liveLocalHost = ""
    try { $lvNow = Get-LocalLiveVoiceInfo; if ($lvNow -and $lvNow.hostUin) { $liveLocalHost = Normalize-MwUid ([string]$lvNow.hostUin) } } catch {}
    if (($curLocalHost -and $ownTag -eq $curLocalHost) -or ($liveLocalHost -and $ownTag -eq $liveLocalHost)) {
        $null = Stop-AiBotchat
        Write-BridgeLog "[AI-CHATWATCH-GUARD] Auto-stopped self-room chatwatch on $ownTag to prevent feedback loop."
        return
    }
    $sentThisTick = 0
    $nowDedup = [DateTime]::UtcNow
    if ($script:AiChatWatchDedup.Count -gt 200) {
        foreach ($dkOld in @($script:AiChatWatchDedup.Keys)) {
            if (($nowDedup - $script:AiChatWatchDedup[$dkOld]).TotalSeconds -gt 90.0) { $script:AiChatWatchDedup.Remove($dkOld) }
        }
    }
    foreach ($rawJ in $items) {
        try {
            $cm = $rawJ | ConvertFrom-Json
            $cUin = if ($null -ne $cm.uin -and [int64]$cm.uin -gt 0) { [string]$cm.uin } else { "" }
            $cSpk = ([string]$cm.speaker).Trim()
            $cTxt = ([string]$cm.content).Trim()
            if (-not $cTxt) { continue }
            $cNormLoop = Get-GuardNormalizedText $cTxt
            if ($cTxt -match '^(?i)(?:\(Phòng kia\)|\(Phong kia\)|\[(?:Nối|Noi|Bên kia|Ben kia)\b)') { continue }
            if ($cNormLoop -match '(?:^|\b)(?:chat|loa|mic)\s+\d{5,}' -or $cNormLoop -match '^(?:loa|mic|chat)\s+(?:phong|dang|da\s+bat|tat|kenh)' -or $cNormLoop -match 'em da bat bot doc chat|em da noi botmic|em da ngat ket noi|ve si ai|nhac nho .* lan \d+/\d+') {
                continue
            }
            if (-not $cUin) {
                # Khi dang noi chat 2 chieu, chi chuyen chat nguoi choi that (cUin > 0), bo qua sys_msg/broadcast/echo
                if ($script:AiChatBridgeOn) { continue }
                if ($cTxt -match '^\[?(?:Chat|CHAT|MIC|LOA|IG|TikTok|Discord|Nối|Bên kia)\b') { continue }
                # Chan spam map-tick he thong (VD: "mini world" ban 20 lan/giay tren map Hat Moi lam treo AI!)
                if ($cNormLoop -match '^(?:mini\s*world|miniworld|ok|ping|tick|\d+)$') { continue }
                $sysKey = "SYS|" + $cNormLoop
                if ($script:AiChatWatchDedup.ContainsKey($sysKey) -and ($nowDedup - $script:AiChatWatchDedup[$sysKey]).TotalSeconds -lt 60.0) { continue }
                $script:AiChatWatchDedup[$sysKey] = $nowDedup
            } else {
                $usrKey = "$cUin|$cNormLoop"
                if ($script:AiChatWatchDedup.ContainsKey($usrKey) -and ($nowDedup - $script:AiChatWatchDedup[$usrKey]).TotalSeconds -lt 3.0) { continue }
                $script:AiChatWatchDedup[$usrKey] = $nowDedup
            }
            if ($sentThisTick -ge 6) { break }
            if (-not $cSpk) { $cSpk = if ($cUin) { "UID_$cUin" } else { "HệThống" } }
            if ($cTxt.Length -gt 135) { $cTxt = $cTxt.Substring(0, 132) + "..." }
            $whoTag = if ($cUin) { "$cSpk($cUin)" } else { $cSpk }
            if ($script:AiChatBridgeOn) {
                $cSpkCl = ($cSpk -replace '#c[0-9a-fA-F]{6}', '' -replace '#[A-Za-z]', '' -replace '[\r\n\t\u2060]', '').Trim()
                $cTxtCl = ($cTxt -replace '#c[0-9a-fA-F]{6}', '' -replace '#[A-Za-z]', '' -replace '[\r\n\t\u2060]', ' ').Trim()
                if (-not $cSpkCl) { $cSpkCl = "UID_$cUin" }
                if (-not $cTxtCl) { continue }
                if ($cNormLoop) { $script:AiChatBridgeLocalEcho[$cNormLoop] = $nowDedup }
                $ecFull = Get-GuardNormalizedText "$cSpkCl $cTxtCl"
                if ($ecFull) { $script:AiChatBridgeLocalEcho[$ecFull] = $nowDedup }
                $colonB = [Text.Encoding]::UTF8.GetString([byte[]]@(0xEF,0xBC,0x9A))
                $rRaw = Send-RawRoomChat ("#cfacc15(Phòng kia) #c38bdf8" + $cSpkCl + "#n" + $colonB + "#n#cffffff" + $cTxtCl)
                if (-not $rRaw -or -not $rRaw.ok -or $rRaw.result -eq 'NO_CHAT_API') {
                    $null = Send-YellowRoomChat "(Phòng kia) ${cSpkCl}: $cTxtCl"
                }
                $null = Write-BridgeLog "[AI-CHATBRIDGE B->A $ownTag] ${whoTag}: $cTxtCl"
            } else {
                $roomChatMsg = "[Chat $ownTag] ${cSpk}: $cTxt"
                $null = Send-YellowRoomChat $roomChatMsg
                $null = Write-BridgeLog "[AI-CHATWATCH->ROOM $ownTag] ${whoTag}: $cTxt"
            }
            $sentThisTick++
            Start-Sleep -Milliseconds 90
        } catch {}
    }
    Update-AiLiveHudOverlay $true
}

$script:MapPresetHat = @(
    @{ id = "30199235629094"; name = "HÁT (1.012)" },
    @{ id = "43101315283232"; name = "HÁT(Mới)" },
    @{ id = "79307735896623"; name = "Bật Mic Hát" },
    @{ id = "65245988414142"; name = "Hát ( Mới )" },
    @{ id = "38608769924054"; name = "Hát (new) [2.9]" },
    @{ id = "20775800659889"; name = "Hát Version New" },
    @{ id = "36521411564844"; name = "Hát (Mới)" },
    @{ id = "93841824859991"; name = "Hát Version New (2)" }
)
$script:MapPresetChat = @(
    @{ id = "79363677503906"; name = "Làng Chill" },
    @{ id = "65516503420009"; name = "Trò Chuyện 3" },
    @{ id = "58017706795760"; name = "Trò chuyện" },
    @{ id = "84775362482925"; name = "trò chuyện" },
    @{ id = "64829531702860"; name = "Trò Chuyện Bee" },
    @{ id = "48968188770383"; name = "tâm sự:3" },
    @{ id = "69326224032637"; name = "Nói chuyện" },
    @{ id = "76906829128475"; name = "Trò chuyện New" },
    @{ id = "11576224664946"; name = "Map Trò Chuyện" },
    @{ id = "28979242605730"; name = "trò chuyện (2)" },
    @{ id = "2750024525865";  name = "Trò chuyện New (2)" }
)
$script:MapPresetCuoi = @(
    @{ id = "33102335081745"; name = "Đám cưới" },
    @{ id = "94945746821099"; name = "map đám cưới" },
    @{ id = "97866139227932"; name = "Đám cưới (2)" }
)
$script:MapPresetNy = @(
    @{ id = "47164269242887"; name = "Map tìm ny" },
    @{ id = "58348330491883"; name = "map tỏ tình 2" },
    @{ id = "42985237382659"; name = "Tìm Ny (new)" },
    @{ id = "29035155168722"; name = "kiếm ny" },
    @{ id = "69111518535659"; name = "map tỏ tình" },
    @{ id = "64211056412236"; name = "Tìm Bồ Yêu" },
    @{ id = "3488832987555";  name = "tìm ny và hẹn hò" },
    @{ id = "93438310578821"; name = "Tìm Ny :))" },
    @{ id = "72530123005024"; name = "Tìm Nyyy" },
    @{ id = "99236513299188"; name = "tìm ny" }
)

$script:LiveLobbyMapsCache = @{ ts = [datetime]::MinValue; items = @() }
function Get-LiveLobbyMapIds([int]$maxPages = 6) {
    $now = Get-Date
    if ($script:LiveLobbyMapsCache.items.Count -gt 0 -and ($now - $script:LiveLobbyMapsCache.ts).TotalSeconds -lt 45) {
        return $script:LiveLobbyMapsCache.items
    }
    $nowTs = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $selfU = if ($OwnerUin -match '^\d{5,}$') { $OwnerUin } else { "1320892358" }
    $urls = New-Object System.Collections.Generic.List[string]
    $uas  = New-Object System.Collections.Generic.List[string]
    for ($ri = 0; $ri -lt $maxPages; $ri++) {
        $rid = [guid]::NewGuid().ToString("N")
        $urls.Add("http://shequ.miniworldgame.com:8080/miniw/map/?act=get_room_new_tab_oversea&uin=$selfU&country=VN&apiid=999&s2t=$nowTs&ver=1.7.15&time=$nowTs&section=VN&requestid=$rid&lang=10&refreshIndex=$ri&json=1")
        $uas.Add("MiniWorld/1.7.15")
    }
    $list = New-Object System.Collections.Generic.List[object]
    $seen = New-Object System.Collections.Generic.HashSet[string]
    try {
        $bodies = [MwFastWeb]::FetchParallel($urls.ToArray(), $uas.ToArray(), 3500)
        foreach ($raw in $bodies) {
            if (-not $raw) { continue }
            try {
                $resp = $raw | ConvertFrom-Json
                if ($resp.recent) {
                    foreach ($m in @($resp.recent)) {
                        $wid = if ($m -and $m.wid) { [string]$m.wid } else { "" }
                        if ($wid -match '^\d{8,18}$' -and $seen.Add($wid)) {
                            $nm = if ($m.name) { ([string]$m.name).Trim() } else { "Map $wid" }
                            $list.Add(@{ id = $wid; name = $nm })
                        }
                    }
                }
                if ($resp.modulesetting) {
                    foreach ($ms in @($resp.modulesetting)) {
                        if ($ms -and $ms.maps) {
                            foreach ($m in @($ms.maps)) {
                                $wid = if ($m -and $m.wid) { [string]$m.wid } else { "" }
                                if ($wid -match '^\d{8,18}$' -and $seen.Add($wid)) {
                                    $nm = if ($m.name) { ([string]$m.name).Trim() } else { "Map $wid" }
                                    $list.Add(@{ id = $wid; name = $nm })
                                }
                            }
                        }
                    }
                }
            } catch {}
        }
    } catch {}
    $arr = $list.ToArray()
    if ($arr.Count -gt 0) {
        $script:LiveLobbyMapsCache = @{ ts = $now; items = $arr }
    }
    return $arr
}

function Get-ScanPresetMaps([string]$mode = "both") {
    $m = (Remove-Diacritics ([string]$mode).ToLower()).Trim()
    $mapIds = New-Object System.Collections.Generic.List[string]
    $mapNames = @{}
    $seen = New-Object System.Collections.Generic.HashSet[string]
    $addList = {
        param($arr, [int]$cap = 120)
        foreach ($x in $arr) {
            if ($mapIds.Count -ge $cap) { break }
            if ($seen.Add([string]$x.id)) {
                $mapIds.Add([string]$x.id)
                $mapNames[[string]$x.id] = [string]$x.name
            }
        }
    }
    $lobby = @(Get-LiveLobbyMapIds 12)
    $lblMode = "Hát + Trò Chuyện + Đám Cưới + Tìm NY"
    $rxHat  = '\bhat\b|karaoke|ca\s*nhac|bat\s*mic'
    $rxChat = 'tro\s*chuyen|tam\s*su|noi\s*chuyen|\bchill\b|ket\s*ban|giao\s*luu'
    $rxCuoi = 'dam\s*cuoi|ket\s*hon|wedding'
    $rxNy   = 'tim\s*ny|kiem\s*ny|to\s*tinh|hen\s*ho|tim\s*bo|nguoi\s*yeu'
    $rxSoc  = "$rxHat|$rxChat|$rxCuoi|$rxNy"
    if ($m -match '^\d{10,18}$') {
        $mapIds.Add($m); $mapNames[$m] = "Map $m"; $lblMode = "Map $m"
    } elseif ($m -in @("hat","ca hat","karaoke")) {
        & $addList $script:MapPresetHat
        $matched = @($lobby | Where-Object { (Remove-Diacritics ([string]$_.name).ToLower()) -match $rxHat })
        & $addList $matched 50
        $lblMode = "Map Hát"
    } elseif ($m -in @("chat","tro chuyen","tam su","chill")) {
        & $addList $script:MapPresetChat
        $matched = @($lobby | Where-Object { (Remove-Diacritics ([string]$_.name).ToLower()) -match $rxChat })
        & $addList $matched 50
        $lblMode = "Map Trò Chuyện"
    } elseif ($m -in @("cuoi","dam cuoi","damcuoi","ket hon","wedding")) {
        & $addList $script:MapPresetCuoi
        $matched = @($lobby | Where-Object { (Remove-Diacritics ([string]$_.name).ToLower()) -match $rxCuoi })
        & $addList $matched 50
        $lblMode = "Map Đám Cưới"
    } elseif ($m -in @("ny","tim ny","timny","kiem ny","to tinh","hen ho","dating")) {
        & $addList $script:MapPresetNy
        $matched = @($lobby | Where-Object { (Remove-Diacritics ([string]$_.name).ToLower()) -match $rxNy })
        & $addList $matched 50
        $lblMode = "Map Tìm NY & Tỏ Tình"
    } elseif ($m -in @("sanh","tat ca","all","toan bo")) {
        & $addList $script:MapPresetHat 110
        & $addList $script:MapPresetChat 110
        & $addList $script:MapPresetCuoi 110
        & $addList $script:MapPresetNy 110
        & $addList $lobby 110
        $lblMode = "Toàn Sảnh VN"
    } else {
        & $addList $script:MapPresetHat 80
        & $addList $script:MapPresetChat 80
        & $addList $script:MapPresetCuoi 80
        & $addList $script:MapPresetNy 80
        $matched = @($lobby | Where-Object { (Remove-Diacritics ([string]$_.name).ToLower()) -match $rxSoc })
        & $addList $matched 80
    }
    return @{ ids = $mapIds; names = $mapNames; label = $lblMode }
}

$script:MwDiscordChannelsCache = $null
$script:MwDiscordChannelsMtime = [DateTime]::MinValue
function Get-MwDiscordChannelId([string]$key = "radar", [bool]$forceReload = $false) {
    $chPath = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_channels.json" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_channels.json" }
    $curMt = [DateTime]::MinValue
    try { if (Test-Path $chPath) { $curMt = (Get-Item -LiteralPath $chPath -ErrorAction SilentlyContinue).LastWriteTimeUtc } } catch {}
    if ($forceReload -or (-not $script:MwDiscordChannelsCache) -or ($curMt -ne [DateTime]::MinValue -and $curMt -ne $script:MwDiscordChannelsMtime)) {
        $map = @{
            radar      = ""
            voice_chat = "1583110216487018571"
            watch      = ""
            security   = ""
            cloud      = ""
        }
        try {
            if (Test-Path $chPath) {
                $cj = Get-Content $chPath -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($cj -and $cj.channels) {
                    foreach ($p in $cj.channels.PSObject.Properties) {
                        if ($p.Value -and ([string]$p.Value) -match '^\d{15,22}$') { $map[$p.Name] = [string]$p.Value }
                    }
                }
            }
        } catch {}
        $script:MwDiscordChannelsCache = $map
        $script:MwDiscordChannelsMtime = $curMt
    }
    if ($script:MwDiscordChannelsCache.ContainsKey($key)) { return [string]$script:MwDiscordChannelsCache[$key] }
    return [string]$script:MwDiscordChannelsCache["radar"]
}

function Send-AiDiscordEmbed([string]$channelKey, [string]$title, [string]$description, [int]$color = 3447003) {
    $tok = Get-DiscordBotToken
    if (-not $tok) { return $false }
    if ($title.Length -gt 240) { $title = $title.Substring(0, 240) }
    if ($description.Length -gt 3800) { $description = $description.Substring(0, 3800) + "..." }
    $nodeTag = if ($script:IsGithubRunner) { "GH-24/7" } else { "PC" }
    $payload = @{
        embeds = @(
            @{
                title       = $title
                description = $description
                color       = $color
                timestamp   = [DateTime]::UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ")
                footer      = @{ text = "AI Bridge ($nodeTag) | Owner $OwnerUin" }
            }
        )
    } | ConvertTo-Json -Depth 6 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($payload)
    for ($tryN = 0; $tryN -lt 2; $tryN++) {
        $chId = Get-MwDiscordChannelId $channelKey ($tryN -gt 0)
        if (-not $chId -or $chId -notmatch '^\d{15,22}$') { return $false }
        try {
            $req = [Net.HttpWebRequest]::Create("https://discord.com/api/v10/channels/$chId/messages")
            $req.Method = "POST"
            $req.UserAgent = "DiscordBot (mw_ai_bridge, 2.0)"
            $req.ContentType = "application/json; charset=utf-8"
            $req.Headers.Add("Authorization", "Bot $tok")
            $req.Timeout = 4000
            $req.ReadWriteTimeout = 4000
            $req.KeepAlive = $false
            $req.ContentLength = $bytes.Length
            $st = $req.GetRequestStream()
            try { $st.Write($bytes, 0, $bytes.Length) } finally { $st.Close() }
            $resp = $req.GetResponse()
            try { $resp.Close() } catch {}
            return $true
        } catch {
            $sc = Get-HttpStatus $_.Exception
            if ($sc -eq 404 -and $tryN -eq 0) {
                $script:MwDiscordChannelsCache = $null
                $script:MwDiscordChannelsMtime = [DateTime]::MinValue
                continue
            }
            Write-BridgeLog "[DISCORD-NOTIFY] ERR ch=$channelKey($chId) http=$sc msg=$($_.Exception.Message)"
            return $false
        }
    }
    return $false
}

function Invoke-ScanOpenRooms([string]$mode = "both", [string]$filter = "") {
    $f = (Remove-Diacritics ([string]$filter).ToLower()).Trim()
    $preset = Get-ScanPresetMaps $mode
    $mapIds = $preset.ids
    $mapNames = $preset.names
    $lblMode = $preset.label

    $sr = $null
    if ($mapIds.Count -gt 30) {
        $sr = Invoke-DirectScanMapRooms ($mapIds.ToArray())
    }
    if (-not $sr -or (-not $sr.ok)) {
        $reqJson = (@{ cmd = "scan_map_rooms"; map_ids = @($mapIds) } | ConvertTo-Json -Depth 4 -Compress) + "`n"
        $sr = Invoke-IpcJsonLine $reqJson 12000
    }
    if (-not $sr -or (-not $sr.ok)) {
        $sr = Invoke-DirectScanMapRooms ($mapIds.ToArray())
    }
    if (-not $sr -or (-not $sr.ok)) {
        $err = if ($sr -and $sr.error) { [string]$sr.error } else { "IPC/RoomService chưa sẵn sàng" }
        return @("Không quét được phòng đang mở lúc này ($err).")
    }
    $rawRooms = @($sr.rooms | Where-Object { $_ -and ([int]$_.players -gt 0 -or $_.is_cloud -eq $true) })
    if ($rawRooms.Count -eq 0) {
        return @("[PHÒNG ĐANG MỞ - $lblMode ($($mapIds.Count) map)] Hiện không thấy phòng nào đang mở.")
    }

    # Loc theo yeu cau (co nguoi P2P / dong / cloud / mo / con cho / ten chu phong / UID)
    $rawCloudCnt = @($rawRooms | Where-Object { $_.is_cloud -eq $true }).Count
    $filtered = $rawRooms
    $filterTag = ""
    if ($f -match '^(?:dong|dong\s*nguoi|co\s*nguoi|san\s*nguoi|busy)$') {
        $filtered = @($rawRooms | Where-Object { $_.is_cloud -ne $true -and [int]$_.players -gt 0 })
        $filterTag = " (P2P có người)"
    } elseif ($f -match '^(?:cloud|may\s*chu)$') {
        $filtered = @($rawRooms | Where-Object { $_.is_cloud -eq $true })
        $filterTag = " (Cloud)"
    } elseif ($f -match '^(?:mo|khong\s*khoa|ko\s*khoa|open)$') {
        $filtered = @($rawRooms | Where-Object { $_.locked -ne $true })
        $filterTag = " (Không khóa)"
    } elseif ($f -match '^(?:con\s*cho|chua\s*day|slot|vao\s*duoc)$') {
        $filtered = @($rawRooms | Where-Object { $_.locked -ne $true -and [int]$_.players -lt [int]$_.max_players })
        $filterTag = " (Còn chỗ, không khóa)"
    } elseif ($f -match '^(?:khoa|co\s*mk|locked)$') {
        $filtered = @($rawRooms | Where-Object { $_.locked -eq $true })
        $filterTag = " (Có khóa)"
    } elseif ($f) {
        $filtered = @($rawRooms | Where-Object {
            $on = (Remove-Diacritics ([string]$_.owner_name).ToLower())
            $rn = (Remove-Diacritics ([string]$_.room_name).ToLower())
            $ou = [string]$_.owner_uin
            $on.Contains($f) -or $rn.Contains($f) -or $ou -eq $f
        })
        $filterTag = " (Lọc: $filter)"
    }

    if ($filtered.Count -eq 0) {
        return @("[PHÒNG ĐANG MỞ - $lblMode ($($mapIds.Count) map)$filterTag] Không có phòng nào khớp (bỏ qua $rawCloudCnt Cloud).")
    }

    $openCnt = @($filtered | Where-Object { $_.locked -ne $true }).Count
    $lockCnt = $filtered.Count - $openCnt
    $cloudCnt = @($filtered | Where-Object { $_.is_cloud -eq $true }).Count
    $totalPl = 0
    foreach ($rm in $filtered) { $totalPl += [int]$rm.players }

    # Sap xep: uu tien phong khong khoa, dong nguoi truoc
    $sorted = @($filtered | Sort-Object @{ Expression = { if ($_.locked -eq $true) { 1 } else { 0 } } }, @{ Expression = { -[int]$_.players } })

    $outLines = New-Object System.Collections.Generic.List[string]
    $skipNote = if ($cloudCnt -eq 0 -and $rawCloudCnt -gt 0) { " | ẩn $rawCloudCnt Cloud" } else { " | $cloudCnt Cloud" }
    $outLines.Add("[PHÒNG ĐANG MỞ - $lblMode ($($mapIds.Count) map)$filterTag] $($filtered.Count) phòng ($openCnt mở, $lockCnt khóa$skipNote | $totalPl người):")

    $maxShow = [Math]::Min($sorted.Count, 12)
    $curLine = ""
    for ($i = 0; $i -lt $maxShow; $i++) {
        $r = $sorted[$i]
        $nm = ([string]$r.owner_name).Trim()
        if (-not $nm) { $nm = "UID" }
        if ($nm.Length -gt 14) { $nm = $nm.Substring(0, 14) }
        $ou = [string]$r.owner_uin
        $pl = [int]$r.players
        $mx = [int]$r.max_players
        $mid = [string]$r.map_id
        $mShort = if ($mapNames.ContainsKey($mid)) { $mapNames[$mid] } elseif ($r.room_name) { [string]$r.room_name } else { "Map" }
        if ($mShort.Length -gt 18) { $mShort = $mShort.Substring(0, 18) }
        $tags = @()
        if ($r.is_cloud -eq $true) { $tags += "Cloud" }
        if ($r.locked -eq $true) { $tags += "Khóa" }
        $tags += $mShort
        $item = "$($i+1). $nm($ou) $pl/$mx [$($tags -join ',')]"
        if (-not $curLine) {
            $curLine = $item
        } elseif (($curLine.Length + 3 + $item.Length) -le 186) {
            $curLine = "$curLine | $item"
        } else {
            $outLines.Add($curLine)
            $curLine = $item
            if ($outLines.Count -ge 4) { break }
        }
    }
    if ($curLine -and $outLines.Count -lt 5) { $outLines.Add($curLine) }
    if ($sorted.Count -gt $maxShow -and $outLines.Count -lt 5) {
        $outLines.Add("... và còn $($sorted.Count - $maxShow) phòng khác. Lọc: /AI phong dang mo hat|chat|cloud|con cho|<tên>")
    }
    try {
        $dLines = New-Object System.Collections.Generic.List[string]
        $dLines.Add("Phạm vi: **$lblMode** ($($mapIds.Count) map)$filterTag")
        $dLines.Add("Tổng: **$($filtered.Count) phòng** ($openCnt mở, $lockCnt khóa$skipNote | **$totalPl người**)")
        $dLines.Add("")
        $dMax = [Math]::Min($sorted.Count, 12)
        for ($di = 0; $di -lt $dMax; $di++) {
            $dr = $sorted[$di]
            $dnm = ([string]$dr.owner_name).Trim(); if (-not $dnm) { $dnm = "UID" }
            $dou = [string]$dr.owner_uin
            $dpl = [int]$dr.players; $dmx = [int]$dr.max_players
            $dmid = [string]$dr.map_id
            $dmShort = if ($mapNames.ContainsKey($dmid)) { $mapNames[$dmid] } elseif ($dr.room_name) { [string]$dr.room_name } else { "Map" }
            $dTags = @()
            if ($dr.is_cloud -eq $true) { $dTags += "Cloud" }
            if ($dr.locked -eq $true) { $dTags += "Khóa" }
            $dTags += $dmShort
            $dLines.Add("$($di+1). **$dnm** (``$dou``) — **$dpl/$dmx** [$($dTags -join ', ')]")
        }
        $null = Send-AiDiscordEmbed "radar" "Quét phòng đang mở — $lblMode" ($dLines -join "`n") 3447003
    } catch {}
    return @($outLines)
}

function Start-AiConnectFullRoom([string]$mode = "both", [bool]$preferFullOnly = $true, [string]$rosterText = "", [hashtable]$recentMap = $null) {
    $preset = Get-ScanPresetMaps $mode
    $mapIds = $preset.ids
    $mapNames = $preset.names

    $sr = $null
    if ($mapIds.Count -gt 30) {
        $sr = Invoke-DirectScanMapRooms ($mapIds.ToArray())
    }
    if (-not $sr -or (-not $sr.ok)) {
        $reqJson = (@{ cmd = "scan_map_rooms"; map_ids = @($mapIds) } | ConvertTo-Json -Depth 4 -Compress) + "`n"
        $sr = Invoke-IpcJsonLine $reqJson 12000
    }
    if (-not $sr -or (-not $sr.ok)) {
        $sr = Invoke-DirectScanMapRooms ($mapIds.ToArray())
    }
    if (-not $sr -or (-not $sr.ok)) {
        $err = if ($sr -and $sr.error) { [string]$sr.error } else { "IPC/RoomService chưa sẵn sàng" }
        return "Không quét được phòng đang mở lúc này ($err)."
    }

    $live = Get-LocalLiveVoiceInfo
    $selfA = Normalize-MwUid $OwnerUin
    $selfB = Normalize-MwUid $script:LocalClientUin
    $curHost = Normalize-MwUid $live.hostUin

    $allRooms = @($sr.rooms | Where-Object { $_ -and $_.is_cloud -ne $true -and [int]$_.players -gt 0 -and ([string]$_.owner_uin) -match '^\d{5,12}$' })
    if ($allRooms.Count -eq 0) {
        return "Hiện không thấy phòng P2P nào đang có người mở để kết nối (đã bỏ qua phòng Cloud)."
    }

    # Loai tru phong cua chinh minh / phong minh dang dung (khong tu noi lai phong dang dung)
    $candidates = @($allRooms | Where-Object {
        $ou = Normalize-MwUid ([string]$_.owner_uin)
        $ou -ne $selfA -and $ou -ne $selfB -and (-not $curHost -or $ou -ne $curHost)
    })
    if ($candidates.Count -eq 0) {
        return "Quét $($mapIds.Count) map hiện chỉ thấy phòng bạn đang ở ($curHost), chưa có phòng P2P khác có người để nối."
    }

    # Sap xep uu tien:
    # 1. Phong FULL SLOT (players >= max_players) len dau
    # 2. Uu tien phong P2P (khong phai Cloud) de ca botmic de lan botchat de deu hoat dong tron tru
    # 3. Dong nguoi nhat (players giam dan) & ty le day cao nhat
    $ranked = @($candidates | Sort-Object `
        @{ Expression = { if ([int]$_.max_players -gt 0 -and [int]$_.players -ge [int]$_.max_players) { 0 } else { 1 } } }, `
        @{ Expression = { if ($_.is_cloud -eq $true) { 1 } else { 0 } } }, `
        @{ Expression = { -[int]$_.players } }, `
        @{ Expression = { if ([int]$_.max_players -gt 0) { -([double]$_.players / [double]$_.max_players) } else { 0.0 } } }
    )

    $pick = $ranked[0]
    $pUid = Normalize-MwUid ([string]$pick.owner_uin)
    $pName = ([string]$pick.owner_name).Trim()
    if (-not $pName) { $pName = "UID" }
    $pCur = [int]$pick.players
    $pMax = [int]$pick.max_players
    $pMid = [string]$pick.map_id
    $mShort = if ($mapNames.ContainsKey($pMid)) { $mapNames[$pMid] } elseif ($pick.room_name) { [string]$pick.room_name } else { "Map" }
    $fullTag = if ($pMax -gt 0 -and $pCur -ge $pMax) { "FULL $pCur/$pMax" } else { "$pCur/$pMax" }
    $cloudTag = if ($pick.is_cloud -eq $true) { ",Cloud" } else { "" }
    $roomTag = "phòng $pName($pUid) [$fullTag,$mShort$cloudTag]"

    $null = Write-BridgeLog "[CONNECT-FULL] picked=$pUid ($pName) $fullTag cloud=$($pick.is_cloud) map=$mShort from=$($candidates.Count) rooms"
    $resFull = Start-AiBotmic $pUid "" $true $rosterText $recentMap $true $roomTag
    $null = Send-AiDiscordEmbed "voice_chat" "Quét phòng FULL & tự nối" ("Phòng hiện tại: ``$curHost```nĐã chọn: **$pName** (``$pUid``) [$fullTag | $mShort]`nKết quả: $resFull") 3066993
    return $resFull
}

function Invoke-FindBusyRoomAndConnect([string]$mapMode = "both", [string]$connectKind = "chat", [int]$count = 1, [string]$rosterText = "", [hashtable]$recentMap = $null) {
    $preset = Get-ScanPresetMaps $mapMode
    $mapIds = $preset.ids
    $mapNames = $preset.names
    $lblMode = $preset.label
    $cnt = [Math]::Max(1, [Math]::Min(4, $count))

    $sr = $null
    if ($mapIds.Count -gt 30) {
        $sr = Invoke-DirectScanMapRooms ($mapIds.ToArray())
    }
    if (-not $sr -or (-not $sr.ok)) {
        $reqJson = (@{ cmd = "scan_map_rooms"; map_ids = @($mapIds) } | ConvertTo-Json -Depth 4 -Compress) + "`n"
        $sr = Invoke-IpcJsonLine $reqJson 12000
    }
    if (-not $sr -or (-not $sr.ok)) {
        $sr = Invoke-DirectScanMapRooms ($mapIds.ToArray())
    }
    if (-not $sr -or (-not $sr.ok)) {
        $err = if ($sr -and $sr.error) { [string]$sr.error } else { "RoomService chưa sẵn sàng" }
        return "Không quét được phòng đông lúc này ($err)."
    }

    $selfA = Normalize-MwUid $OwnerUin
    $selfB = Normalize-MwUid $script:LocalClientUin
    $curHost = ""
    if ($script:HeadlessAiActive -and [MwHeadlessAiFollower]::IsAlive()) {
        $curHost = Normalize-MwUid ([MwHeadlessAiFollower]::GetOwner())
    } else {
        try { $live = Get-LocalLiveVoiceInfo; $curHost = Normalize-MwUid $live.hostUin } catch {}
    }

    $withPlayers = @($sr.rooms | Where-Object { $_ -and $_.is_cloud -ne $true -and [int]$_.players -gt 0 -and ([string]$_.owner_uin) -match '^\d{5,12}$' })
    if ($withPlayers.Count -eq 0) {
        return "Quét $lblMode ($($mapIds.Count) map) hiện chưa thấy phòng P2P (thường) nào đang có người chơi để nối (đã bỏ qua phòng Cloud)."
    }

    $candidates = @($withPlayers | Where-Object {
        $ou = Normalize-MwUid ([string]$_.owner_uin)
        $ou -ne $selfA -and $ou -ne $selfB -and (-not $curHost -or $ou -ne $curHost)
    })
    if ($candidates.Count -eq 0) {
        return "Quét $lblMode ($($mapIds.Count) map) hiện chỉ thấy phòng bạn đang ở ($curHost), chưa có phòng P2P khác có người để nối."
    }

    # Sap xep: dong nguoi nhat truoc, uu tien phong khong khoa, uu tien P2P on dinh cho noi chat/mic
    $ranked = @($candidates | Sort-Object `
        @{ Expression = { -[int]$_.players } }, `
        @{ Expression = { if ($_.locked -eq $true) { 1 } else { 0 } } }, `
        @{ Expression = { if ($_.is_cloud -eq $true) { 1 } else { 0 } } }
    )

    $pickedUins = New-Object System.Collections.Generic.List[string]
    $pickedLabels = New-Object System.Collections.Generic.List[string]
    $seenU = New-Object System.Collections.Generic.HashSet[string]
    foreach ($rm in $ranked) {
        $u = Normalize-MwUid ([string]$rm.owner_uin)
        if (-not $u -or (-not $seenU.Add($u))) { continue }
        $nm = ([string]$rm.owner_name).Trim(); if (-not $nm) { $nm = "UID" }
        if ($nm.Length -gt 12) { $nm = $nm.Substring(0, 12) }
        $mid = [string]$rm.map_id
        $ms = if ($mapNames.ContainsKey($mid)) { $mapNames[$mid] } elseif ($rm.room_name) { [string]$rm.room_name } else { "Map" }
        $pickedUins.Add($u)
        $pickedLabels.Add("$nm($u) $($rm.players)/$($rm.max_players)[$ms]")
        if ($pickedUins.Count -ge $cnt) { break }
    }
    if ($pickedUins.Count -eq 0) {
        return "Không lọc được phòng hợp lệ để nối trong $lblMode."
    }

    $uidArg = ($pickedUins -join " ")
    $pickedSummary = ($pickedLabels -join ", ")
    $null = Write-BridgeLog "[FIND-CONNECT] mode=$mapMode kind=$connectKind cnt=$cnt picked=$pickedSummary"

    $finalMsg = ""
    $kindTitle = switch ($connectKind) {
        "chat"       { "Nối Chat" }
        "mic"        { "Nối Mic 2 chiều" }
        "mic_listen" { "Nghe Mic 1 chiều" }
        "mic_speak"  { "Phát Loa Tổng" }
        default      { "Nối Chat + Mic" }
    }
    switch ($connectKind) {
        "chat" {
            $res = Start-AiChatBridge $uidArg "" $rosterText $recentMap
            $finalMsg = "Đã quét phòng đông ($pickedSummary) -> $res"
        }
        "mic" {
            $res = Start-AiMicBridge $uidArg "" $rosterText $recentMap $false $false $false $false
            $finalMsg = "Đã quét phòng đông ($pickedSummary) -> $res"
        }
        "mic_listen" {
            $res = Start-AiMicBridge $uidArg "" $rosterText $recentMap $false $true $false $false
            $finalMsg = "Đã quét phòng đông ($pickedSummary) -> $res"
        }
        "mic_speak" {
            $res = Start-AiMicBridge $uidArg "" $rosterText $recentMap $false $false $false $true
            $finalMsg = "Đã quét phòng đông ($pickedSummary) -> $res"
        }
        default {
            $rChat = Start-AiChatBridge $uidArg "" $rosterText $recentMap
            $rMic  = Start-AiMicBridge $uidArg "" $rosterText $recentMap $false $false $false $false
            $finalMsg = "Đã quét phòng đông ($pickedSummary) -> Chat: $rChat | Mic: $rMic"
        }
    }
    $discDesc = "Chế độ: **$kindTitle** | Phạm vi: **$lblMode** ($($mapIds.Count) map)`nPhòng đang đứng: ``$curHost```nPhòng đã nối: **$pickedSummary**`nKết quả: $finalMsg"
    $null = Send-AiDiscordEmbed "voice_chat" "Quét phòng & $kindTitle" $discDesc 3066993
    return $finalMsg
}

function Answer-ProfileFieldQuestion([string]$uid, [string]$aspect) {
    # Thong tin MXH chinh chu cua chu phong Minhhh& (0ms, khong can tra mang)
    if ((Test-IsOwnerUin $uid) -and $aspect -match 'dis|discord|dc|fb|facebook|tik|tiktok|ttok|mxh|in4|bio|lien\s*he') {
        if ($aspect -match 'dis|discord|dc') {
            $dLiveArr = @(Get-DiscordProfile "1133687971560816681")
            $dLive0 = if ($dLiveArr.Count -gt 0) { [string]$dLiveArr[0] } else { "" }
            if ($dLive0 -and $dLive0.StartsWith('[Discord]')) {
                return ("Discord của chủ phòng Minhhh&: " + ($dLive0 -replace '^\[Discord\]\s*', ''))
            }
            return "Discord của chủ phòng Minhhh&: minhman20056e4 (ID: 1133687971560816681)."
        }
        if ($aspect -match 'fb|facebook') { return "Chủ phòng Minhhh& không dùng Facebook." }
        if ($aspect -match 'tik|tiktok|ttok') { return "TikTok của chủ phòng Minhhh&: đừng chuỗi." }
        return "Liên hệ chủ phòng Minhhh& — Discord: minhman20056e4 | TikTok: đừng chuỗi | Facebook: không có."
    }
    $d = Get-MwProfileCard $uid
    if (-not $d) { return "" }
    Record-PlayerSocialLinks $d.uid $d.nick $d.mood
    switch -Regex ($aspect) {
        '^(?:ten|nick|nickname|name|ten\s*la\s*gi|ten\s*gi|la\s*ai)$' {
            return "Tên của UID $($d.uid): $($d.nick)."
        }
        'online|offline|trang\s*thai|dang\s*o\s*dau|o\s*phong|trong\s*phong' {
            $stTxt = if ($d.online) { "Online" + $(if ($d.room) { " — Đang trong phòng: $($d.room)" } else { "" }) } else { "Offline" }
            return "$($d.nick) ($($d.uid)): $stTxt."
        }
        'nam hay nu|gioi tinh|trai hay gai|con trai|con gai' {
            $g = if ($d.gender -and $d.gender -notmatch '^[-—]+$') { $d.gender } else { "chưa đặt giới tính" }
            return "Hồ sơ $($d.nick) ($($d.uid)) ghi giới tính: $g."
        }
        'may gi|thiet bi|dien thoai|dt gi|choi pc|choi dt|he dieu hanh' {
            return "$($d.nick) ($($d.uid)) đang dùng: $($d.osShort)."
        }
        'tao acc|ngay tao|acc moi|acc cu|choi lau' {
            return "$($d.nick) ($($d.uid)) tạo acc lúc $($d.create), đăng nhập cuối $($d.lastIn)."
        }
        'coin|nap|giau|dau|bean' {
            return "$($d.nick) ($($d.uid)) hiện có Coin: $($d.coin) | Skin: $($d.skin)."
        }
        'ban be|follow|theo doi' {
            return "$($d.nick) ($($d.uid)) — Bạn bè: $($d.fr) | Cấp cây: $($d.tree)."
        }
        'nuoc nao|quoc gia|o dau' {
            return "$($d.nick) ($($d.uid)) thuộc khu vực: $($d.country)."
        }
        'acc phu|clone|trung' {
            $altStr = if ($d.altList.Count -gt 0) { ($d.altList -join ", ") } else { "không thấy acc trùng nào" }
            return "Acc trùng của $($d.nick) ($($d.uid)) trong kho $($d.altTotal) acc: $altStr."
        }
        'ig|ins|insta|instagram|dis|discord|dc|fb|facebook|tik|tiktok|ttok|zalo|tam\s*trang|tieu\s*su|bio|mxh|in4' {
            $m = [string]$d.mood
            if (-not $m) {
                if (Test-IsOwnerUin $uid) { return "Chủ phòng Minhhh& không ghi IG (Discord: minhman20056e4 | TikTok: đừng chuỗi | Facebook: không có)." }
                return "Hồ sơ $($d.nick) ($($d.uid)) không ghi tâm trạng hay tài khoản mạng xã hội nào."
            }
            if ($aspect -match 'ig|ins|insta') {
                if ($m -match '(?i)(?:^|[\s|,;/])(?:ig|ins|insta(?:gram)?)\s*[:=\-@]?\s*([A-Za-z0-9._-]{2,40})') {
                    $igH = $Matches[1].TrimEnd('.', ',', ';')
                    $igLiveArr = @(Get-InstagramProfile $igH)
                    $igLive0 = if ($igLiveArr.Count -gt 0) { [string]$igLiveArr[0] } else { "" }
                    if ($igLive0 -and $igLive0.StartsWith('[IG]')) {
                        $igBrief = $igLive0 -replace '^\[IG\]\s*', ''
                        return (Safe-TruncateUtf16 "IG của $($d.nick) ($($d.uid)): $igBrief" 188)
                    }
                    return "IG của $($d.nick) ($($d.uid)): @$igH (tâm trạng: $m)."
                }
                return "Hồ sơ $($d.nick) ($($d.uid)) không ghi IG. Tâm trạng hiện tại: $m."
            }
            if ($aspect -match 'dis|discord|dc') {
                if ($m -match '(?i)(?:^|[\s|,;/])(?:dis(?:cord)?|dc)\s*[:=\-@]?\s*([A-Za-z0-9._#-]{2,40})') {
                    $disH = $Matches[1].TrimEnd('.', ',', ';')
                    $disLiveArr = @(Get-DiscordProfile $disH)
                    $disLive0 = if ($disLiveArr.Count -gt 0) { [string]$disLiveArr[0] } else { "" }
                    if ($disLive0 -and $disLive0.StartsWith('[Discord]')) {
                        $disBrief = $disLive0 -replace '^\[Discord\]\s*', ''
                        return (Safe-TruncateUtf16 "Discord của $($d.nick) ($($d.uid)): $disBrief" 188)
                    }
                    return "Discord của $($d.nick) ($($d.uid)): @$disH (tâm trạng: $m)."
                }
                return "Hồ sơ $($d.nick) ($($d.uid)) không ghi Discord. Tâm trạng hiện tại: $m."
            }
            if ($aspect -match 'fb|facebook') {
                if ($m -match '(?i)(?:^|[\s|,;/])(?:fb|facebook)\s*[:=\-@]?\s*([^\s|,;]{2,50})') {
                    return "Facebook của $($d.nick) ($($d.uid)): $($Matches[1]) (tâm trạng: $m)."
                }
                return "Hồ sơ $($d.nick) ($($d.uid)) không ghi Facebook. Tâm trạng hiện tại: $m."
            }
            if ($aspect -match 'tik|tiktok|ttok') {
                if ($m -match '(?i)(?:^|[\s|,;/])(?:tik(?:tok)?|ttok|tt)\s*[:=\-@]?\s*([A-Za-z0-9._-]{2,40})') {
                    $ttH = $Matches[1].TrimEnd('.', ',', ';')
                    $ttLiveArr = @(Get-TikTokProfile $ttH)
                    $ttLive0 = if ($ttLiveArr.Count -gt 0) { [string]$ttLiveArr[0] } else { "" }
                    if ($ttLive0 -and $ttLive0.StartsWith('[TikTok]')) {
                        $ttBrief = $ttLive0 -replace '^\[TikTok\]\s*', ''
                        return (Safe-TruncateUtf16 "TikTok của $($d.nick) ($($d.uid)): $ttBrief" 188)
                    }
                    return "TikTok của $($d.nick) ($($d.uid)): @$ttH (tâm trạng: $m)."
                }
                return "Hồ sơ $($d.nick) ($($d.uid)) không ghi TikTok. Tâm trạng hiện tại: $m."
            }
            if ($aspect -match 'zalo') {
                if ($m -match '(?i)(?:^|[\s|,;/])(?:zalo|zl)\s*[:=\-@]?\s*([A-Za-z0-9._+-]{2,40})') {
                    return "Zalo của $($d.nick) ($($d.uid)): $($Matches[1]) (tâm trạng: $m)."
                }
                return "Hồ sơ $($d.nick) ($($d.uid)) không ghi Zalo. Tâm trạng hiện tại: $m."
            }
            return "Tâm trạng / in4 của $($d.nick) ($($d.uid)): $m."
        }
        default { return "" }
    }
}

function Invoke-MwCheckAlts([string]$uid) {
    $uid = Normalize-MwUid $uid
    if (-not ($uid -match '^\d{5,}$')) { return "UID khong hop le." }
    $altRes = Get-AltsMatches $uid "" ""
    if ($altRes.list.Count -gt 0) { return "UID $uid trung IP/May voi (kho $($altRes.total)): " + ($altRes.list -join ", ") }
    return "UID $uid khong phat hien acc trung (kho $($altRes.total) acc)."
}

function Invoke-MwSendMode([string]$mode, [string]$uid) {
    $uid = Normalize-MwUid $uid
    if (-not ($uid -match '^\d{5,}$') -or -not (Test-Path $MwProfileExe)) { return "ERR_UID" }
    try {
        $outLines = @(& $MwProfileExe --send $mode $uid 2>$null)
        $ec = $LASTEXITCODE
        $outStr = ($outLines -join " ").Trim()
        if ($ec -ne 0) { return "ERR_SEND_${mode}:exit=$ec ($outStr)" }
        return "OK_SEND_${mode}:$uid"
    } catch {
        return "ERR_SEND_${mode}"
    }
}

function Invoke-HeadlessVoiceCtrl([string]$mode, [string]$uid, [int]$kickSec = 3600, [int]$baseSalt = 6) {
    $uid = Normalize-MwUid $uid
    if (-not ($uid -match '^\d{5,12}$')) { return "ERR_UID" }
    $ymCh = Get-CurrentYouMeChannel
    $baseDirV = if ($script:BridgeDir) { $script:BridgeDir } else { "C:\Users\PC\Desktop\mw_bot_cpp" }
    $vExe = Join-Path $baseDirV "mw_voice_relay.exe"
    if (-not (Test-Path $vExe)) { $vExe = Join-Path $baseDirV "mw_voice.exe" }
    $isUnlockMode = ($mode -in @("open_mic","unmute_mic","unmute"))

    # Layer 1: ChatPush WS client-side voice UI lock/unlock (TeamVocieManage.TeamVocieOption — same as Discord ?khoamic)
    $cpOut = ""
    if ($mode -ne "soft_mute") {
        $cpMode = if ($isUnlockMode) { "voice_unban_all" } else { "voice_ban_all" }
        try { $cpOut = Invoke-MwSendMode $cpMode $uid } catch {}
    }
    $cpOk = ($cpOut -like "OK_*")

    if (-not $ymCh) {
        if ($cpOk) { return $(if ($isUnlockMode) { "OK_CHATPUSH_VOICE_UNBAN:$uid" } else { "OK_CHATPUSH_VOICE_BAN:$uid" }) }
        return "ERR_NO_VOICE_CHAN"
    }
    if (-not (Test-Path $vExe)) {
        if ($cpOk) { return $(if ($isUnlockMode) { "OK_CHATPUSH_VOICE_UNBAN:$uid" } else { "OK_CHATPUSH_VOICE_BAN:$uid" }) }
        return "ERR_NO_VOICE_EXE"
    }

    $runOnce = {
        param([string]$flag, [string]$targetU, [int]$kSec, [int]$reg, [int]$salt)
        $sIdx = ($salt % 7)
        if ($sIdx -lt 0) { $sIdx = 0 }
        $ctrlU = Get-MwSignedVoiceUin $ymCh "ai_scan" $sIdx
        try { if ([MwHeadlessAntiMicGuard]::IsAlive()) { [MwHeadlessAntiMicGuard]::SendCmd("ADD_ALLOW $ctrlU") } } catch {}
        $argStr = if ($flag -eq "--kick") {
            "--kick `"$ymCh`" $ctrlU $targetU $kSec $reg"
        } else {
            "$flag `"$ymCh`" $ctrlU $targetU"
        }
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $vExe
        $psi.Arguments = $argStr
        $psi.WorkingDirectory = $baseDirV
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
        $p = [System.Diagnostics.Process]::Start($psi)
        if (-not $p) { return "ERR_SPAWN" }
        try { Register-LocalGuardUidFile $ctrlU $p.Id } catch {}
        $buf = New-Object System.Collections.Generic.List[string]
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $rt = $null
        while ($sw.ElapsedMilliseconds -lt 14000) {
            if ($null -eq $rt) { $rt = $p.StandardOutput.ReadLineAsync() }
            $rem = [int][Math]::Max(50, [Math]::Min(350, 14000 - $sw.ElapsedMilliseconds))
            if ($rt.Wait($rem)) {
                $ln = $rt.Result
                $rt = $null
                if ($null -eq $ln) { break }
                $t = $ln.Trim()
                if ($t) {
                    $buf.Add($t)
                    if ($t.StartsWith("OK ") -or $t.StartsWith("ERR ")) { break }
                }
            } elseif ($p.HasExited) {
                if ($rt.Wait(400)) {
                    $ln = $rt.Result; $rt = $null
                    if ($ln) { $buf.Add($ln.Trim()) }
                }
                break
            }
        }
        try { if (-not $p.HasExited) { $p.Kill(); [void]$p.WaitForExit(500) } } catch {}
        try { $p.Dispose() } catch {}
        try { [MwAiVoiceRunner]::PruneLocalGuardUids($baseDirV) } catch {}
        return ($buf.ToArray() -join " | ")
    }

    if ($isUnlockMode) {
        $healedViaGuard = $false
        try {
            if ([MwHeadlessAntiMicGuard]::IsAlive() -and [MwHeadlessAntiMicGuard]::GetChannel() -eq $ymCh) {
                [MwHeadlessAntiMicGuard]::SendCmd("HEAL $uid")
                $healedViaGuard = $true
            }
        } catch {}
        $outU = & $runOnce "--unmute" $uid 0 3 $baseSalt
        if ($outU -match '(?:^|\|\s*)OK\s+') { return "OK_YOUME_UNMUTE:$uid" }
        if ($healedViaGuard) { return "OK_GUARD_HEAL:$uid" }
        if ($cpOk) { return "OK_CHATPUSH_VOICE_UNBAN:$uid" }
        return "ERR_YOUME_UNMUTE:$outU"
    }

    if ($mode -eq "soft_mute") {
        $outM = & $runOnce "--mute" $uid 0 3 $baseSalt
        if ($outM -match '(?:^|\|\s*)OK\s+') { return "OK_YOUME_MUTE:$uid" }
        return "ERR_YOUME_MUTE:$outM"
    }

    # Layer 2: Hard lock via YouMe --kick (exact parity with Discord ?khoamic), with cross-edge & --mute fallback
    $sec = [Math]::Max(30, [Math]::Min(3600, $kickSec))
    $outK = & $runOnce "--kick" $uid $sec 3 $baseSalt
    if ($outK -match '(?:^|\|\s*)OK\s+') { return "OK_YOUME_KICK:${uid}:${sec}s" }
    if ($outK -like '*not_in_voice*' -and $outK -match "members=\d+:\[[^\]]*\b$([regex]::Escape($uid))\b") {
        $altPairs = @(@(1,5), @(0,4), @(2,3))
        foreach ($ap in $altPairs) {
            $outAlt = & $runOnce "--kick" $uid $sec $ap[0] $ap[1]
            if ($outAlt -match '(?:^|\|\s*)OK\s+') { return "OK_YOUME_KICK:${uid}:${sec}s" }
        }
    }
    $outFb = & $runOnce "--mute" $uid 0 3 (($baseSalt + 1) % 7)
    if ($outFb -match '(?:^|\|\s*)OK\s+') { return "OK_YOUME_MUTE:$uid" }
    if ($cpOk) { return "OK_CHATPUSH_VOICE_BAN:$uid" }
    return "ERR_YOUME_LOCK:$outK"
}

function Invoke-HeadlessVoiceCtrlBatch([string]$mode, [string[]]$uids, [int]$kickSec = 3600) {
    $resMap = @{}
    $cleanUids = @($uids | ForEach-Object { Normalize-MwUid $_ } | Where-Object { $_ -match '^\d{5,12}$' } | Select-Object -Unique | Select-Object -First 16)
    if ($cleanUids.Count -eq 0) { return $resMap }
    if ($cleanUids.Count -eq 1) {
        $resMap[$cleanUids[0]] = Invoke-HeadlessVoiceCtrl $mode $cleanUids[0] $kickSec 6
        return $resMap
    }
    $ymCh = Get-CurrentYouMeChannel
    $baseDirV = if ($script:BridgeDir) { $script:BridgeDir } else { "C:\Users\PC\Desktop\mw_bot_cpp" }
    $vExe = Join-Path $baseDirV "mw_voice_relay.exe"
    if (-not (Test-Path $vExe)) { $vExe = Join-Path $baseDirV "mw_voice.exe" }
    $isUnlock = ($mode -in @("open_mic","unmute_mic","unmute"))
    $cpMode = if ($isUnlock) { "voice_unban_all" } else { "voice_ban_all" }
    $sec = [Math]::Max(30, [Math]::Min(3600, $kickSec))

    # Fire ChatPush voice_ban_all / voice_unban_all for all targets first (fast) + optional guard HEAL on unlock
    $cpOkMap = @{}
    foreach ($uC in $cleanUids) {
        $rCp = ""
        try { $rCp = Invoke-MwSendMode $cpMode $uC } catch {}
        $cpOkMap[$uC] = ($rCp -like "OK_*")
        if ($isUnlock) {
            try {
                if ([MwHeadlessAntiMicGuard]::IsAlive() -and [MwHeadlessAntiMicGuard]::GetChannel() -eq $ymCh) {
                    [MwHeadlessAntiMicGuard]::SendCmd("HEAL $uC")
                }
            } catch {}
        }
    }
    if (-not $ymCh -or -not (Test-Path $vExe)) {
        foreach ($uC in $cleanUids) {
            $resMap[$uC] = if ($cpOkMap[$uC]) { $(if ($isUnlock) { "OK_CHATPUSH_VOICE_UNBAN:$uC" } else { "OK_CHATPUSH_VOICE_BAN:$uC" }) } else { "ERR_NO_VOICE_CHAN" }
        }
        return $resMap
    }

    # Run YouMe --kick / --unmute in parallel batches of 4 using distinct signed ai_scan salts 2..5
    $flagB = if ($isUnlock) { "--unmute" } else { "--kick" }
    for ($bi = 0; $bi -lt $cleanUids.Count; $bi += 4) {
        $chunkEnd = [Math]::Min($cleanUids.Count - 1, $bi + 3)
        $chunk = $cleanUids[$bi..$chunkEnd]
        $jobs = New-Object System.Collections.Generic.List[object]
        for ($ci = 0; $ci -lt $chunk.Count; $ci++) {
            $uJ = $chunk[$ci]
            $saltJ = 2 + $ci
            $ctrlJ = Get-MwSignedVoiceUin $ymCh "ai_scan" $saltJ
            try { if ([MwHeadlessAntiMicGuard]::IsAlive()) { [MwHeadlessAntiMicGuard]::SendCmd("ADD_ALLOW $ctrlJ") } } catch {}
            $argJ = if ($isUnlock) { "--unmute `"$ymCh`" $ctrlJ $uJ" } else { "--kick `"$ymCh`" $ctrlJ $uJ $sec 3" }
            $psiJ = New-Object System.Diagnostics.ProcessStartInfo
            $psiJ.FileName = $vExe
            $psiJ.Arguments = $argJ
            $psiJ.WorkingDirectory = $baseDirV
            $psiJ.UseShellExecute = $false
            $psiJ.CreateNoWindow = $true
            $psiJ.RedirectStandardOutput = $true
            $psiJ.RedirectStandardError = $true
            $psiJ.StandardOutputEncoding = [Text.Encoding]::UTF8
            $pJ = $null
            try { $pJ = [System.Diagnostics.Process]::Start($psiJ) } catch {}
            if ($pJ) {
                try { Register-LocalGuardUidFile $ctrlJ $pJ.Id } catch {}
                $jobs.Add([pscustomobject]@{ Uid = $uJ; Proc = $pJ; Task = $pJ.StandardOutput.ReadLineAsync(); Buf = (New-Object System.Collections.Generic.List[string]); Done = $false; Ok = $false })
            } else {
                $resMap[$uJ] = if ($cpOkMap[$uJ]) { $(if ($isUnlock) { "OK_CHATPUSH_VOICE_UNBAN:$uJ" } else { "OK_CHATPUSH_VOICE_BAN:$uJ" }) } else { "ERR_SPAWN" }
            }
        }
        $swB = [System.Diagnostics.Stopwatch]::StartNew()
        while ($swB.ElapsedMilliseconds -lt 13000) {
            $anyOpen = $false
            foreach ($jb in $jobs) {
                if ($jb.Done) { continue }
                $anyOpen = $true
                if ($jb.Task -and $jb.Task.IsCompleted) {
                    $lnJ = $null
                    try { $lnJ = $jb.Task.Result } catch {}
                    $jb.Task = $null
                    if ($null -eq $lnJ) {
                        $jb.Done = $true
                    } else {
                        $tJ = $lnJ.Trim()
                        if ($tJ) {
                            $jb.Buf.Add($tJ)
                            if ($tJ.StartsWith("OK ")) { $jb.Ok = $true; $jb.Done = $true }
                            elseif ($tJ.StartsWith("ERR ")) { $jb.Done = $true }
                        }
                        if (-not $jb.Done) { $jb.Task = $jb.Proc.StandardOutput.ReadLineAsync() }
                    }
                } elseif ($jb.Proc.HasExited) {
                    if ($jb.Task -and $jb.Task.Wait(200)) {
                        $lnJ2 = $null
                        try { $lnJ2 = $jb.Task.Result } catch {}
                        if ($lnJ2) {
                            $tJ2 = $lnJ2.Trim()
                            $jb.Buf.Add($tJ2)
                            if ($tJ2.StartsWith("OK ")) { $jb.Ok = $true }
                        }
                    }
                    $jb.Done = $true
                }
            }
            if (-not $anyOpen) { break }
            Start-Sleep -Milliseconds 60
        }
        foreach ($jb in $jobs) {
            try { if (-not $jb.Proc.HasExited) { $jb.Proc.Kill(); [void]$jb.Proc.WaitForExit(300) } } catch {}
            try { $jb.Proc.Dispose() } catch {}
            if ($jb.Ok) {
                $resMap[$jb.Uid] = if ($isUnlock) { "OK_YOUME_UNMUTE:$($jb.Uid)" } else { "OK_YOUME_KICK:$($jb.Uid):${sec}s" }
            } elseif ($cpOkMap[$jb.Uid]) {
                $resMap[$jb.Uid] = if ($isUnlock) { "OK_CHATPUSH_VOICE_UNBAN:$($jb.Uid)" } else { "OK_CHATPUSH_VOICE_BAN:$($jb.Uid)" }
            } elseif (-not $isUnlock) {
                $fbM = Invoke-HeadlessVoiceCtrl "soft_mute" $jb.Uid 0 5
                $resMap[$jb.Uid] = if ($fbM -like "OK_*") { $fbM } else { "ERR_YOUME_BATCH:" + ($jb.Buf.ToArray() -join " | ") }
            } else {
                $resMap[$jb.Uid] = "ERR_YOUME_BATCH:" + ($jb.Buf.ToArray() -join " | ")
            }
        }
        try { [MwAiVoiceRunner]::PruneLocalGuardUids($baseDirV) } catch {}
    }
    return $resMap
}

$script:No1001AttackProcs = @{ botlag = $null; xoanguoi = $null }

function Stop-No1001SwarmAttack([string]$which = "both") {
    $keys = if ($which -in @("botlag","xoanguoi")) { @($which) } else { @("botlag","xoanguoi") }
    $stopped = 0
    foreach ($k in $keys) {
        $p = $script:No1001AttackProcs[$k]
        if ($p) {
            try {
                if (-not $p.HasExited) {
                    try { $p.StandardInput.WriteLine("QUIT"); $p.StandardInput.Flush() } catch {}
                    if (-not $p.WaitForExit(500)) { $p.Kill() }
                    $stopped++
                }
            } catch {}
            try { $p.Dispose() } catch {}
            $script:No1001AttackProcs[$k] = $null
        }
    }
    if ($which -in @("both","botlag")) { $script:Flood = $null }
    try {
        $pat = if ($which -eq "botlag") { '*--botlag*' } elseif ($which -eq "xoanguoi") { '*--xoanguoi*' } else { '*--botlag*|*--xoanguoi*' }
        Get-CimInstance Win32_Process -Filter "Name='mw_chatwatch.exe'" -ErrorAction SilentlyContinue | Where-Object {
            if ($which -eq "botlag") { $_.CommandLine -like '*--botlag*' }
            elseif ($which -eq "xoanguoi") { $_.CommandLine -like '*--xoanguoi*' }
            else { $_.CommandLine -like '*--botlag*' -or $_.CommandLine -like '*--xoanguoi*' }
        } | ForEach-Object {
            try { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue; $stopped++ } catch {}
        }
    } catch {}
    return $stopped
}

function Invoke-No1001SwarmAttack([string]$kind, [string]$rawTarget, [string]$arg1, [string]$arg2, [string]$rosterText, [hashtable]$recentMap) {
    $k = if ($kind -eq "xoanguoi") { "xoanguoi" } else { "botlag" }
    $lbl = if ($k -eq "xoanguoi") { "Bot Xóa Người" } else { "Bot Lag" }
    $tRaw = ([string]$rawTarget).Trim()
    $a1 = ([string]$arg1).Trim()
    $a2 = ([string]$arg2).Trim()
    $normAll = (Remove-Diacritics ("$tRaw $a1 $a2").ToLower()).Trim()
    if ($normAll -match '\b(off|stop|tat|ngat|dung)\b') {
        $sc = Stop-No1001SwarmAttack $k
        return "Đã dừng $lbl ($sc tiến trình)."
    }
    $keepLoop = ($normAll -match '\b(loop|giu|treo|keep|lien tuc)\b')
    $cwExe = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_chatwatch.exe" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_chatwatch.exe" }
    if (-not (Test-Path $cwExe)) { return "Thiếu mw_chatwatch.exe để chạy $lbl." }

    $curOwner = ""
    if ($script:HeadlessAiActive -and [MwHeadlessAiFollower]::IsAlive()) {
        $curOwner = Normalize-MwUid ([MwHeadlessAiFollower]::GetOwner())
    } else {
        try { $lv = Get-LocalLiveVoiceInfo; if ($lv -and $lv.hostUin) { $curOwner = Normalize-MwUid $lv.hostUin } } catch {}
    }

    $tNorm = ""
    if ($tRaw -and $tRaw -notin @("0","all","others","phong","here","loop","giu","treo")) {
        $tNorm = Resolve-TargetUid $tRaw $rosterText $recentMap
        if (-not $tNorm -and $tRaw -match '^\d{5,12}$') { $tNorm = Normalize-MwUid $tRaw }
    } elseif ($a1 -and $a1 -notin @("0","all","others","phong","here","loop","giu","treo","stop","off","tat","botlag","xoanguoi")) {
        $tNorm = Resolve-TargetUid $a1 $rosterText $recentMap
        if (-not $tNorm -and $a1 -match '^\d{5,12}$') { $tNorm = Normalize-MwUid $a1 }
    }

    $roomArg = ""
    $tgtCsv = "all"
    if ($tNorm -and $tNorm -match '^\d{5,12}$' -and (-not (Test-IsOwnerUin $tNorm))) {
        $inCurRoom = ($curOwner -and (
            ($tNorm -eq $curOwner) -or
            ($script:HeadlessRoomPlayers -and $script:HeadlessRoomPlayers.ContainsKey($tNorm)) -or
            ($rosterText -and $rosterText -match [regex]::Escape($tNorm))
        ))
        if ($inCurRoom -and $curOwner) {
            $roomArg = $curOwner
            $tgtCsv = if ($tNorm -eq $curOwner) { "all" } else { $tNorm }
        } else {
            $roomArg = $tNorm
            $tgtCsv = "all"
        }
    } elseif ($curOwner -and $curOwner -match '^\d{5,12}$') {
        $roomArg = $curOwner
        $tgtCsv = "all"
    } else {
        return "Chưa xác định được phòng/UID mục tiêu cho $lbl. Gõ: /AI $k <UID hoặc tên>."
    }

    $null = Stop-No1001SwarmAttack $k
    $loopArg = if ($keepLoop) { "1" } else { "0" }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $cwExe
    $psi.Arguments = "--$k $roomArg $tgtCsv $loopArg"
    $psi.WorkingDirectory = (Split-Path -Parent $cwExe)
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $false
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8

    $proc = [System.Diagnostics.Process]::Start($psi)
    if (-not $proc) { return "Không khởi chạy được $lbl." }
    $resLine = ""
    $swW = [System.Diagnostics.Stopwatch]::StartNew()
    $tagPref = if ($k -eq "xoanguoi") { "XOANGUOI_RES " } else { "BOTLAG_RES " }
    $readTask = $null
    while ($swW.ElapsedMilliseconds -lt 6500) {
        if ($null -eq $readTask) {
            $readTask = $proc.StandardOutput.ReadLineAsync()
        }
        $remMs = [int][Math]::Max(50, [Math]::Min(400, 6500 - $swW.ElapsedMilliseconds))
        if ($readTask.Wait($remMs)) {
            $ln = $readTask.Result
            $readTask = $null
            if ($null -eq $ln) { break }
            if ($ln.StartsWith($tagPref)) {
                $resLine = $ln.Substring($tagPref.Length).Trim()
                break
            }
        } elseif ($proc.HasExited) {
            if ($readTask.Wait(500)) {
                $ln = $readTask.Result
                $readTask = $null
                if ($null -eq $ln) { break }
                if ($ln.StartsWith($tagPref)) {
                    $resLine = $ln.Substring($tagPref.Length).Trim()
                    break
                }
            } else {
                break
            }
        }
    }
    $jRes = $null
    if ($resLine) { try { $jRes = $resLine | ConvertFrom-Json } catch {} }
    if (-not $jRes -or (-not $jRes.ok)) {
        try { if (-not $proc.HasExited) { $proc.Kill() }; $proc.Dispose() } catch {}
        $errTxt = if ($jRes -and $jRes.error) { [string]$jRes.error } else { "timeout_hoac_khong_ket_noi_duoc" }
        if ($errTxt -eq "cloud_room_not_supported") { return "$lbl không hỗ trợ phòng Cloud (chỉ P2P không 1001)." }
        return "$lbl thất bại ($errTxt)."
    }

    if ($keepLoop -and (-not $proc.HasExited)) {
        $script:No1001AttackProcs[$k] = $proc
    } else {
        # De one-shot tu chay xong 1.5s-3.5s va tu thoat (khong block AI loop)
        $script:No1001AttackProcs[$k] = $proc
    }

    $tgtsArr = @($jRes.targets)
    if ($k -eq "botlag" -and $tgtsArr.Count -gt 0) {
        foreach ($tu in ($tgtsArr | Select-Object -First 3)) {
            $null = Invoke-MwSendMode "overflow" ([string]$tu)
        }
    }
    $loopNote = if ($keepLoop) { " | chế độ giữ loop (tắt: /AI tat $k)" } else { "" }
    Write-BridgeLog "[NO1001-$($k.ToUpper())] room=$($jRes.room) targets=$($tgtsArr.Count) loop=$keepLoop bot=$($jRes.bot_uin) net=$($jRes.net_ms)ms"
    return "Đã bật $lbl P2P (phòng $($jRes.room), $($tgtsArr.Count) mục tiêu, $($jRes.net_ms)ms$loopNote)."
}

function Invoke-MwKickCombo([string]$uid) {
    $uid = Normalize-MwUid $uid
    if (-not ($uid -match '^\d{5,}$') -or -not (Test-Path $MwProfileExe)) { return "ERR_UID" }
    $rKick = Invoke-MwSendMode "kick" $uid
    $rCap  = Invoke-MwSendMode "capture" $uid
    $rOv   = Invoke-MwSendMode "overflow" $uid
    if ($rKick -like "OK_*" -or $rCap -like "OK_*" -or $rOv -like "OK_*") {
        return "OK_KICK_COMBO:$uid (kick=$($rKick -like 'OK_*'),cap=$($rCap -like 'OK_*'),ov=$($rOv -like 'OK_*'))"
    }
    return "ERR_KICK_COMBO:$rKick"
}

# Doc danh sach UID dang bi khoa mom tu Lua _G._mw_chatmute_orig (song sot qua ca restart daemon)
function Get-MutedChatUids() {
    $r = Invoke-IpcEval "local o={}; if type(_G._mw_chatmute_orig)=='table' then for u,_ in pairs(_G._mw_chatmute_orig) do o[#o+1]=tostring(u) end end; return table.concat(o,'|')"
    $list = New-Object System.Collections.Generic.List[string]
    if ($r -and $r.ok -and $r.result) {
        foreach ($x in ([string]$r.result -split '\|')) {
            if ($x -match '^\d{5,}$') { $list.Add((Normalize-MwUid $x)) }
        }
    }
    return $list
}

# Khoa/mo chat THUAN (CHU PHONG/CLOUD: PermitsSubSystem CS_PERMIT_MUTE=6 native khong doi ten; KHACH P2P: Host Packet 0xfaa chat gate m_nickName=' ').
# TUYET DOI KHONG goi YouMe (khong khoa loa/mic), KHONG goi setActionAttrState (khong khoa di chuyen), KHONG kick/ban, KHONG setAllMuteMode.
function Invoke-PureMuteChat([string]$uid, [bool]$doMute, [string]$fallbackNick = "") {
    $uid = Normalize-MwUid $uid
    if (-not ($uid -match '^\d{5,}$') -or (Test-IsOwnerUin $uid)) { return "ERR_UID" }
    $qFb = Quote-Lua $fallbackNick
    $muteFlag = if ($doMute) { "true" } else { "false" }
    $lua = @"
local u = tonumber($uid)
if not u or u <= 0 then return 'ERR_UID' end
local doMute = $muteFlag
_G._mw_chatmute_orig = _G._mw_chatmute_orig or {}
_G._mw_chatmute_nickgate = _G._mw_chatmute_nickgate or {}
local function curNick(id)
  if ClientCurGame and ClientCurGame.getNumPlayerBriefInfo then
    local n = ClientCurGame:getNumPlayerBriefInfo() or 0
    for i = 0, n - 1 do
      local b = ClientCurGame:getPlayerBriefInfo(i)
      if b and tonumber(b.uin) == id then
        local nm = tostring(b.nickname or b.name or '')
        if nm ~= '' and nm ~= ' ' then return nm end
      end
    end
  end
  return ''
end
local myUin = (AccountManager and AccountManager.getUin and tonumber(AccountManager:getUin())) or 0
local hostUin = (ClientCurGame and ClientCurGame.getHostUin and tonumber(ClientCurGame:getHostUin())) or 0
local isHost = false
if ClientCurGame and ClientCurGame.isHost then
  local okH, rH = pcall(function() return ClientCurGame:isHost() end)
  if okH and rH then isHost = true end
end
if (not isHost) and myUin > 0 and hostUin > 0 and myUin == hostUin then isHost = true end
local isRent = false
if ROOM_SERVER_RENT ~= nil and GetGameInfo then
  local okR, gi = pcall(GetGameInfo)
  if okR and gi and gi.GetRoomHostType then
    local okT, rt = pcall(function() return gi:GetRoomHostType() end)
    if okT and rt == ROOM_SERVER_RENT then isRent = true end
  end
end
if doMute then
  local orig = curNick(u)
  if orig == '' then orig = $qFb end
  if orig == '' or orig == ' ' then orig = tostring(u) end
  if not _G._mw_chatmute_orig[u] then _G._mw_chatmute_orig[u] = orig end
end
local muteBit = CS_PERMIT_MUTE or 6
local did = 0
local modeTag = 'NONE'
if type(PermitsCallModuleScript) == 'function' then
  if isRent then
    pcall(PermitsCallModuleScript, 'setCSPlayerPermits', u, muteBit, doMute)
    if pcall(PermitsCallModuleScript, 'sendCSHostPermitMsg', u, muteBit, doMute) then did = did + 1 end
    pcall(PermitsCallModuleScript, 'sendCSClientPermitMsg', u)
    modeTag = 'CS_PERMIT'
  elseif isHost then
    local cur = 0
    pcall(function() cur = PermitsCallModuleScript('getPlayerPermits', u, muteBit) or 0 end)
    if (doMute and cur ~= 1) or ((not doMute) and cur == 1) then
      if pcall(PermitsCallModuleScript, 'setPlayerMute', u) then did = did + 1 end
    else
      did = did + 1
    end
    pcall(PermitsCallModuleScript, 'setPlayerGamePermits', u, 2, muteBit, doMute)
    pcall(PermitsCallModuleScript, 'sendPermitMsg', u)
    modeTag = 'HOST_PERMIT'
  end
end
local needNickGate = (doMute and (not isHost) and (not isRent)) or ((not doMute) and _G._mw_chatmute_nickgate[u])
if needNickGate then
  local gateNick = ' '
  if not doMute then
    gateNick = _G._mw_chatmute_orig[u] or $qFb
    if gateNick == '' or gateNick == ' ' then gateNick = curNick(u) end
    if gateNick == '' or gateNick == ' ' then gateNick = tostring(u) end
  end
  _G._msr_tBord = false
  if not _G._Active_ or not (_G.GameVmSeversList and _G.GameVmSeversList.chat) then
    if InitGameAPI then pcall(InitGameAPI) end
    if GameVmTriggerInit then pcall(GameVmTriggerInit) end
    if GameVMClassSevers and GameVMClassSevers.Singleton then pcall(function() GameVMClassSevers:Singleton() end) end
  end
  if ScriptSupportTask and SSTASKID then
    if SSTASKID.HOST_BordCast then
      if pcall(function() ScriptSupportTask:reportTaskToHost(SSTASKID.HOST_BordCast, {'actor', 'setnickname', {u, gateNick}}) end) then did = did + 1 end
    end
    if SSTASKID.ACTOR_SET_NAME then
      local payload = { targetid = u, name = gateNick }
      if pcall(function() ScriptSupportTask:reportTaskToHost(SSTASKID.ACTOR_SET_NAME, payload) end) then did = did + 1 end
    end
  end
  _G._mw_chatmute_nickgate[u] = doMute and true or nil
  modeTag = (modeTag == 'NONE') and 'CHAT_GATE' or (modeTag .. '+CHAT_GATE')
end
if not doMute then
  _G._mw_chatmute_orig[u] = nil
  _G._mw_chatmute_nickgate[u] = nil
end
return (did > 0) and ('OK_PURE_' .. (doMute and 'MUTE_CHAT:' or 'UNMUTE_CHAT:') .. tostring(u) .. ':' .. modeTag) or 'ERR_PURE_MUTE'
"@
    $r = Invoke-IpcEval $lua
    if ($r -and $r.ok -and $r.result) {
        if ($doMute) { $script:LastMutedUid = $uid }
        return [string]$r.result
    }
    return "ERR_IPC_MUTE_CHAT"
}
function Invoke-IpcCmd([hashtable]$payload) {
    $req = ($payload | ConvertTo-Json -Compress) + "`n"
    return Invoke-IpcJsonLine $req 5000
}

# === TICH HOP PHAT NHAC YOUME (?nhac) CHO /AI (C# background worker, 0-block vong poll) ===
if (-not ([System.Management.Automation.PSTypeName]'MwMusicPlayer').Type) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Threading;

public static class MwMusicPlayer {
    private static readonly object _lk = new object();

    private static long DeriveSignedMusicUin(string baseDir, string channelId, int salt, Random rng) {
        try {
            string tok = "";
            string tokPath = Path.Combine(baseDir, "token.txt");
            if (File.Exists(tokPath)) tok = File.ReadAllText(tokPath, Encoding.UTF8).Trim();
            if (string.IsNullOrEmpty(tok)) tok = (Environment.GetEnvironmentVariable("DISCORD_TOKEN") ?? "").Trim();
            if (!string.IsNullOrEmpty(tok) && !string.IsNullOrEmpty(channelId)) {
                string payload = "mw_guard_v1|" + tok + "|" + channelId + "|ai_music|" + salt.ToString();
                using (var md5 = MD5.Create()) {
                    byte[] h = md5.ComputeHash(Encoding.UTF8.GetBytes(payload));
                    string hex = BitConverter.ToString(h).Replace("-", "").ToLowerInvariant();
                    ulong v = Convert.ToUInt64(hex.Substring(0, 12), 16);
                    return 1338100000L + (long)(v % 900000UL);
                }
            }
        } catch {}
        return 1338869500L + rng.Next(0, 499);
    }

    private static void RegisterLocalMusicUid(string baseDir, long uid, int pid) {
        if (string.IsNullOrEmpty(baseDir) || uid <= 0 || pid <= 0) return;
        bool taken = false;
        System.Threading.Mutex mx = null;
        try {
            mx = new System.Threading.Mutex(false, "Local\\MwLocalMusicUidLock");
            try { taken = mx.WaitOne(2000); } catch (System.Threading.AbandonedMutexException) { taken = true; }
            string path = Path.Combine(baseDir, "mw_local_music_uid.txt");
            var keep = new List<string>();
            if (File.Exists(path)) {
                foreach (string raw in File.ReadAllLines(path)) {
                    string ln = (raw ?? "").Trim();
                    int bar = ln.IndexOf('|');
                    if (bar <= 0) continue;
                    string oldU = ln.Substring(0, bar).Trim();
                    int oldPid = 0;
                    if (!int.TryParse(ln.Substring(bar + 1).Trim(), out oldPid) || oldPid <= 0) continue;
                    if (oldPid == pid && oldU == uid.ToString()) continue;
                    try {
                        using (var pr = Process.GetProcessById(oldPid)) {
                            if (!pr.HasExited) keep.Add(oldU + "|" + oldPid.ToString());
                        }
                    } catch {}
                }
            }
            keep.Add(uid.ToString() + "|" + pid.ToString());
            File.WriteAllText(path, string.Join("\r\n", keep.ToArray()) + "\r\n", new UTF8Encoding(false));
        } catch {} finally {
            if (mx != null) {
                if (taken) { try { mx.ReleaseMutex(); } catch {} }
                try { mx.Dispose(); } catch {}
            }
        }
    }
    private static readonly ConcurrentQueue<string> _notices = new ConcurrentQueue<string>();
    private static Process _voiceProc = null;
    private static Process _dlProc = null;
    private static HttpWebRequest _dlReq = null;
    private static int _gen = 0;
    private static string _title = "";
    private static string _chan = "";
    private static int _vol = 45;
    private static bool _repeat = true;
    private static string _eq = "hifi";

    public static string GetEq() {
        lock (_lk) { return _eq; }
    }

    public static bool SetEq(string preset) {
        if (string.IsNullOrEmpty(preset)) preset = "hifi";
        string p = preset.Trim().ToLowerInvariant();
        if (p != "hifi" && p != "bass" && p != "vocal" && p != "chill" && p != "raw") p = "hifi";
        lock (_lk) {
            _eq = p;
            if (_voiceProc != null && !_voiceProc.HasExited) {
                try {
                    _voiceProc.StandardInput.WriteLine("EQ " + p);
                    _voiceProc.StandardInput.Flush();
                    return true;
                } catch { return false; }
            }
            return true;
        }
    }

    public static string[] DrainNotices() {
        var list = new System.Collections.Generic.List<string>();
        string s;
        while (_notices.TryDequeue(out s)) list.Add(s);
        return list.ToArray();
    }

    public static bool IsPlaying() {
        lock (_lk) {
            return _voiceProc != null && !_voiceProc.HasExited;
        }
    }

    public static string StatusLine() {
        lock (_lk) {
            if (_voiceProc != null && !_voiceProc.HasExited) {
                return "Đang phát: " + (_title.Length > 0 ? _title : "Nhạc phòng") + " (âm lượng " + _vol + "%).";
            }
            if ((_dlProc != null && !_dlProc.HasExited) || _dlReq != null) {
                return "Đang tải nhạc: " + (_title.Length > 0 ? _title : "Nhạc phòng") + "...";
            }
            return "Hiện không có nhạc đang phát.";
        }
    }

    public static void Stop() {
        Process vp = null;
        Process dp = null;
        HttpWebRequest dr = null;
        lock (_lk) {
            Interlocked.Increment(ref _gen);
            vp = _voiceProc; _voiceProc = null;
            dp = _dlProc; _dlProc = null;
            dr = _dlReq; _dlReq = null;
            _title = "";
            _chan = "";
        }
        try {
            if (dr != null) dr.Abort();
        } catch {}
        try {
            if (dp != null && !dp.HasExited) dp.Kill();
        } catch {}
        try {
            if (vp != null && !vp.HasExited) {
                try { vp.StandardInput.WriteLine("STOP"); vp.StandardInput.Flush(); } catch {}
                if (!vp.WaitForExit(1200)) {
                    try { vp.Kill(); } catch {}
                    try { vp.WaitForExit(800); } catch {}
                }
            }
        } catch {}
        try { if (dp != null) dp.Dispose(); } catch {}
        try { if (vp != null) vp.Dispose(); } catch {}
    }

    public static bool SendPipeCmd(string cmdLine) {
        lock (_lk) {
            if (_voiceProc == null || _voiceProc.HasExited) return false;
            try {
                _voiceProc.StandardInput.WriteLine(cmdLine);
                _voiceProc.StandardInput.Flush();
                if (cmdLine.StartsWith("VOL ")) {
                    int v;
                    if (int.TryParse(cmdLine.Substring(4).Trim(), out v)) _vol = Math.Max(0, Math.Min(100, v));
                }
                return true;
            } catch {
                return false;
            }
        }
    }

    private static string QuoteArg(string s) {
        if (s == null) return "\"\"";
        return "\"" + s.Replace("\"", " ").Replace("\r", " ").Replace("\n", " ") + "\"";
    }

    private static bool IsPrivateOrReservedIpv4(byte[] b, int off) {
        byte b0 = b[off];
        byte b1 = b[off + 1];
        byte b2 = b[off + 2];
        if (b0 == 0 || b0 == 10 || b0 == 127) return true; // 0.0.0.0/8, 10.0.0.0/8, 127.0.0.0/8
        if (b0 == 100 && (b1 & 0xC0) == 64) return true;   // 100.64.0.0/10 (CGNAT)
        if (b0 == 169 && b1 == 254) return true;           // 169.254.0.0/16 (link-local / cloud IMDS)
        if (b0 == 172 && b1 >= 16 && b1 <= 31) return true; // 172.16.0.0/12
        if (b0 == 192 && b1 == 168) return true;           // 192.168.0.0/16
        if (b0 == 192 && b1 == 0 && (b2 == 0 || b2 == 2)) return true; // 192.0.0.0/24, 192.0.2.0/24
        if (b0 == 192 && b1 == 88 && b2 == 99) return true; // 192.88.99.0/24 (deprecated 6to4 relay)
        if (b0 == 198 && (b1 == 18 || b1 == 19)) return true; // 198.18.0.0/15
        if (b0 == 198 && b1 == 51 && b2 == 100) return true;  // 198.51.100.0/24
        if (b0 == 203 && b1 == 0 && b2 == 113) return true;   // 203.0.113.0/24
        if (b0 >= 224) return true;                        // multicast + reserved + broadcast
        return false;
    }

    private static bool IsPrivateOrReservedIp(IPAddress ip) {
        if (ip == null) return true;
        if (ip.AddressFamily == AddressFamily.InterNetwork) {
            byte[] b = ip.GetAddressBytes();
            if (b.Length != 4) return true;
            return IsPrivateOrReservedIpv4(b, 0);
        }
        if (ip.AddressFamily == AddressFamily.InterNetworkV6) {
            if (IPAddress.IPv6Any.Equals(ip) || IPAddress.IPv6Loopback.Equals(ip)
                || ip.IsIPv6Multicast || ip.IsIPv6LinkLocal || ip.IsIPv6SiteLocal || ip.IsIPv6Teredo) {
                return true;
            }
            byte[] b = ip.GetAddressBytes();
            if (b.Length != 16) return true;
            if ((b[0] & 0xFE) == 0xFC) return true;                    // fc00::/7 (ULA)
            if (b[0] == 0xFE && (b[1] & 0xC0) == 0x80) return true;    // fe80::/10 (link-local)
            if (b[0] == 0xFE && (b[1] & 0xC0) == 0xC0) return true;    // fec0::/10 (site-local)
            if (b[0] == 0xFF) return true;                             // ff00::/8 (multicast)
            // RFC 6666 discard-only 100::/64
            if (b[0] == 0x01 && b[1] == 0 && b[2] == 0 && b[3] == 0
                && b[4] == 0 && b[5] == 0 && b[6] == 0 && b[7] == 0) {
                return true;
            }
            bool zeroPrefix8 = true;
            for (int i = 0; i < 8; ++i) {
                if (b[i] != 0) { zeroPrefix8 = false; break; }
            }
            if (zeroPrefix8 && b[8] == 0 && b[9] == 0
                && ((b[10] == 0xFF && b[11] == 0xFF) || (b[10] == 0x00 && b[11] == 0x00))) {
                return IsPrivateOrReservedIpv4(b, 12);
            }
            // RFC 2765 SIIT IPv4-translated ::ffff:0:a.b.c.d
            if (zeroPrefix8 && b[8] == 0xFF && b[9] == 0xFF && b[10] == 0 && b[11] == 0) {
                return IsPrivateOrReservedIpv4(b, 12);
            }
            // RFC 6052 well-known NAT64 64:ff9b::/96
            if (b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xFF && b[3] == 0x9B
                && b[4] == 0 && b[5] == 0 && b[6] == 0 && b[7] == 0
                && b[8] == 0 && b[9] == 0 && b[10] == 0 && b[11] == 0) {
                return IsPrivateOrReservedIpv4(b, 12);
            }
            // RFC 8215 local-use NAT64 64:ff9b:1::/48
            if (b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xFF && b[3] == 0x9B && b[4] == 0x00 && b[5] == 0x01) {
                return true;
            }
            // Teredo 2001::/32, Benchmarking 2001:2::/48, ORCHID/ORCHIDv2 2001:10::/28 & 2001:20::/28, Documentation 2001:db8::/32
            if (b[0] == 0x20 && b[1] == 0x01) {
                if (b[2] == 0 && b[3] == 0) return true;
                if (b[2] == 0 && b[3] == 0x02 && b[4] == 0 && b[5] == 0) return true;
                if (b[2] == 0 && ((b[3] & 0xF0) == 0x10 || (b[3] & 0xF0) == 0x20)) return true;
                if (b[2] == 0x0D && b[3] == 0xB8) return true;
            }
            if (b[0] == 0x20 && b[1] == 0x02) {
                if (IsPrivateOrReservedIpv4(b, 2)) return true;
            }
            return false;
        }
        return true;
    }

    public static bool IsPublicHttpUrl(string rawUrl, out string reason) {
        reason = "";
        if (string.IsNullOrWhiteSpace(rawUrl)) { reason = "invalid_length"; return false; }
        string u = rawUrl.Trim();
        if (u.Length == 0 || u.Length > 4096) { reason = "invalid_length"; return false; }
        for (int i = 0; i < u.Length; ++i) {
            char c = u[i];
            if (c <= 0x20 || c == 0x7F || c == '"' || c == '\'' || c == '<' || c == '>' || c == '\\') {
                reason = "invalid_chars";
                return false;
            }
        }
        Uri uri;
        if (!Uri.TryCreate(u, UriKind.Absolute, out uri)) { reason = "malformed_url"; return false; }
        if (!string.Equals(uri.Scheme, Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase)
            && !string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)) {
            reason = "unsupported_scheme";
            return false;
        }
        if (!string.IsNullOrEmpty(uri.UserInfo)) { reason = "userinfo_not_allowed"; return false; }

        string host = (uri.DnsSafeHost ?? "").Trim().ToLowerInvariant();
        if (host.Length >= 2 && host[0] == '[' && host[host.Length - 1] == ']') {
            host = host.Substring(1, host.Length - 2);
        }
        host = host.TrimEnd('.');
        if (host.Length == 0) { reason = "empty_host"; return false; }
        if (host.IndexOf('%') >= 0) { reason = "invalid_host"; return false; }

        if (host == "localhost" || host == "metadata" || host == "metadata.google.internal"
            || host.EndsWith(".localhost", StringComparison.Ordinal)
            || host.EndsWith(".local", StringComparison.Ordinal)
            || host.EndsWith(".internal", StringComparison.Ordinal)
            || host.EndsWith(".localdomain", StringComparison.Ordinal)) {
            reason = "internal_host";
            return false;
        }

        IPAddress parsedIp;
        if (IPAddress.TryParse(host, out parsedIp)) {
            if (IsPrivateOrReservedIp(parsedIp)) { reason = "private_ip"; return false; }
            return true;
        }

        if (host.IndexOf('.') < 0) { reason = "internal_host"; return false; }

        try {
            IPAddress[] addrs = Dns.GetHostAddresses(host);
            if (addrs == null || addrs.Length == 0) { reason = "dns_failed"; return false; }
            for (int i = 0; i < addrs.Length; ++i) {
                if (IsPrivateOrReservedIp(addrs[i])) { reason = "private_ip"; return false; }
            }
            return true;
        } catch {
            reason = "dns_failed";
            return false;
        }
    }

    public static bool DownloadDirectAudio(string rawUrl, string destPath, long maxBytes, int expectedGen, out string finalUrl, out string errCode) {
        return DownloadDirectAudioCore(rawUrl, destPath, maxBytes, expectedGen, out finalUrl, out errCode, null);
    }

    public static bool DownloadDirectAudioCore(string rawUrl, string destPath, long maxBytes, int expectedGen, out string finalUrl, out string errCode, Func<string, int, string> customValidator) {
        finalUrl = "";
        errCode = "";
        try { if (File.Exists(destPath)) File.Delete(destPath); } catch {}
        string curUrl = (rawUrl ?? "").Trim();
        const int kMaxHops = 5;

        for (int hop = 0; hop <= kMaxHops; ++hop) {
            if (expectedGen >= 0 && Thread.VolatileRead(ref _gen) != expectedGen) {
                errCode = "cancelled";
                return false;
            }
            if (customValidator != null) {
                string vErr = customValidator(curUrl, hop);
                if (!string.IsNullOrEmpty(vErr)) {
                    errCode = "blocked_private_url:" + vErr;
                    return false;
                }
            } else {
                string reason;
                if (!IsPublicHttpUrl(curUrl, out reason)) {
                    errCode = "blocked_private_url:" + reason;
                    return false;
                }
            }

            Uri curUri;
            if (!Uri.TryCreate(curUrl, UriKind.Absolute, out curUri)
                || (!string.Equals(curUri.Scheme, Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase)
                    && !string.Equals(curUri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))) {
                errCode = "invalid_url";
                return false;
            }

            var req = (HttpWebRequest)WebRequest.Create(curUri);
            req.Method = "GET";
            req.UserAgent = "Mozilla/5.0";
            req.Timeout = 25000;
            req.ReadWriteTimeout = 25000;
            req.AllowAutoRedirect = false;
            req.Proxy = null;

            lock (_lk) {
                if (expectedGen >= 0 && Thread.VolatileRead(ref _gen) != expectedGen) {
                    errCode = "cancelled";
                    return false;
                }
                _dlReq = req;
            }

            try {
                HttpWebResponse resp = null;
                try {
                    resp = (HttpWebResponse)req.GetResponse();
                } catch (WebException we) {
                    if (expectedGen >= 0 && Thread.VolatileRead(ref _gen) != expectedGen) {
                        try { if (we.Response != null) we.Response.Close(); } catch {}
                        errCode = "cancelled";
                        return false;
                    }
                    resp = we.Response as HttpWebResponse;
                    if (resp == null) {
                        errCode = "http_error";
                        return false;
                    }
                }

                using (resp) {
                    int sc = (int)resp.StatusCode;
                    if (sc == 301 || sc == 302 || sc == 303 || sc == 307 || sc == 308) {
                        if (hop == kMaxHops) {
                            errCode = "too_many_redirects";
                            return false;
                        }
                        string loc = resp.Headers["Location"];
                        if (string.IsNullOrWhiteSpace(loc)) {
                            errCode = "invalid_redirect_location";
                            return false;
                        }
                        loc = loc.Trim();
                        int fragIdx = loc.IndexOf('#');
                        if (fragIdx >= 0) {
                            loc = loc.Substring(0, fragIdx).Trim();
                        }
                        if (loc.Length == 0) {
                            errCode = "invalid_redirect_location";
                            return false;
                        }
                        for (int i = 0; i < loc.Length; ++i) {
                            char c = loc[i];
                            if (c <= 0x20 || c == 0x7F || c == '\\') {
                                errCode = "invalid_redirect_location";
                                return false;
                            }
                        }
                        if (loc.StartsWith("///", StringComparison.Ordinal)) {
                            errCode = "invalid_redirect_location";
                            return false;
                        }
                        // Detect explicit RFC 3986 scheme ([A-Za-z][A-Za-z0-9+.-]*:) before any '/' or '?'
                        int colonIdx = loc.IndexOf(':');
                        if (colonIdx > 0) {
                            int slashIdx = loc.IndexOf('/');
                            int queryIdx = loc.IndexOf('?');
                            if ((slashIdx < 0 || colonIdx < slashIdx) && (queryIdx < 0 || colonIdx < queryIdx)) {
                                char c0 = loc[0];
                                bool isScheme = (c0 >= 'A' && c0 <= 'Z') || (c0 >= 'a' && c0 <= 'z');
                                for (int i = 1; isScheme && i < colonIdx; ++i) {
                                    char ch = loc[i];
                                    if (!((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z')
                                          || (ch >= '0' && ch <= '9') || ch == '+' || ch == '-' || ch == '.')) {
                                        isScheme = false;
                                    }
                                }
                                if (isScheme) {
                                    string sch = loc.Substring(0, colonIdx).ToLowerInvariant();
                                    if (sch == "http" || sch == "https") {
                                        if (!loc.Substring(colonIdx).StartsWith("://", StringComparison.Ordinal)) {
                                            errCode = "invalid_redirect_location";
                                            return false;
                                        }
                                    } else {
                                        errCode = "blocked_private_url:unsupported_redirect_scheme";
                                        return false;
                                    }
                                }
                            }
                        }
                        Uri nextUri;
                        if (!Uri.TryCreate(curUri, loc, out nextUri)) {
                            errCode = "invalid_redirect_location";
                            return false;
                        }
                        if (!string.Equals(nextUri.Scheme, Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase)
                            && !string.Equals(nextUri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)) {
                            errCode = "blocked_private_url:unsupported_redirect_scheme";
                            return false;
                        }
                        curUrl = nextUri.GetLeftPart(UriPartial.Query);
                        continue;
                    }

                    if (sc < 200 || sc >= 300) {
                        errCode = "http_" + sc;
                        return false;
                    }
                    if (resp.ContentLength > maxBytes) {
                        errCode = "file_too_large";
                        return false;
                    }

                    bool completed = false;
                    try {
                        using (var rs = resp.GetResponseStream()) {
                            if (rs == null) {
                                errCode = "empty_stream";
                                return false;
                            }
                            using (var fs = new FileStream(destPath, FileMode.Create, FileAccess.Write, FileShare.None)) {
                                byte[] buf = new byte[32768];
                                long total = 0;
                                int nr;
                                while ((nr = rs.Read(buf, 0, buf.Length)) > 0) {
                                    if (expectedGen >= 0 && Thread.VolatileRead(ref _gen) != expectedGen) {
                                        errCode = "cancelled";
                                        return false;
                                    }
                                    total += nr;
                                    if (total > maxBytes) {
                                        errCode = "file_too_large";
                                        return false;
                                    }
                                    fs.Write(buf, 0, nr);
                                }
                                if (expectedGen >= 0 && Thread.VolatileRead(ref _gen) != expectedGen) {
                                    errCode = "cancelled";
                                    return false;
                                }
                                if (total < 512) {
                                    errCode = "file_too_small";
                                    return false;
                                }
                            }
                        }
                        completed = true;
                        finalUrl = curUri.AbsoluteUri;
                        return true;
                    } catch {
                        if (expectedGen >= 0 && Thread.VolatileRead(ref _gen) != expectedGen) {
                            errCode = "cancelled";
                        } else if (string.IsNullOrEmpty(errCode)) {
                            errCode = "download_error";
                        }
                        return false;
                    } finally {
                        if (!completed) {
                            try { if (File.Exists(destPath)) File.Delete(destPath); } catch {}
                        }
                    }
                }
            } finally {
                lock (_lk) {
                    if (_dlReq == req) _dlReq = null;
                }
            }
        }
        errCode = "too_many_redirects";
        return false;
    }

    private static void CleanupCachePrefix(string baseDir, string prefix) {
        try {
            if (string.IsNullOrEmpty(baseDir) || string.IsNullOrEmpty(prefix) || !Directory.Exists(baseDir)) return;
            foreach (string f in Directory.GetFiles(baseDir, prefix + ".*")) {
                try { File.Delete(f); } catch {}
            }
        } catch {}
    }

    private static void CleanupOldMusicCaches(string baseDir, string keepPrefix) {
        try {
            if (string.IsNullOrEmpty(baseDir) || !Directory.Exists(baseDir)) return;
            foreach (string f in Directory.GetFiles(baseDir, "_ai_music_cache*")) {
                string name = Path.GetFileName(f);
                if (!string.IsNullOrEmpty(keepPrefix) && name.StartsWith(keepPrefix + ".", StringComparison.OrdinalIgnoreCase)) continue;
                try { File.Delete(f); } catch {}
            }
        } catch {}
    }

    public static void PlayAsync(string ymChannelId, string query, int vol, bool repeat, string baseDir, string pyExe, string ffmpegDir, string displayTitle) {
        Stop();
        int myGen;
        vol = Math.Max(0, Math.Min(100, vol));
        string initLabel = !string.IsNullOrEmpty(displayTitle) ? displayTitle : query;
        lock (_lk) {
            myGen = Interlocked.Increment(ref _gen);
            _title = initLabel;
            _chan = ymChannelId;
            _vol = vol;
            _repeat = repeat;
        }

        var th = new Thread(() => {
            string cachePrefix = "_ai_music_cache_" + myGen;
            try {
                string voiceExe = Path.Combine(baseDir, "mw_voice.exe");
                if (!File.Exists(voiceExe)) {
                    _notices.Enqueue("Bật nhạc chưa thành công.");
                    return;
                }

                CleanupOldMusicCaches(baseDir, cachePrefix);

                string localPath = query.Trim();
                string low = localPath.ToLowerInvariant();
                string resolvedTitle = !string.IsNullOrEmpty(displayTitle) ? displayTitle : localPath;
                bool isUrl = low.StartsWith("http://") || low.StartsWith("https://");

                if (!isUrl && File.Exists(localPath)) {
                    if (string.IsNullOrEmpty(displayTitle)) resolvedTitle = Path.GetFileNameWithoutExtension(localPath);
                    string ext = Path.GetExtension(localPath).ToLowerInvariant();
                    string asciiMp3 = Path.Combine(baseDir, cachePrefix + ".mp3");
                    string asciiWav = Path.Combine(baseDir, cachePrefix + ".wav");
                    if (ext == ".mp3") {
                        if (!string.Equals(Path.GetFullPath(localPath), Path.GetFullPath(asciiMp3), StringComparison.OrdinalIgnoreCase)) {
                            File.Copy(localPath, asciiMp3, true);
                        }
                        localPath = asciiMp3;
                    } else if (ext == ".wav") {
                        if (!string.Equals(Path.GetFullPath(localPath), Path.GetFullPath(asciiWav), StringComparison.OrdinalIgnoreCase)) {
                            File.Copy(localPath, asciiWav, true);
                        }
                        localPath = asciiWav;
                    } else {
                        // Convert .m4a/.flac/.ogg/.aac -> pure-ASCII 48kHz stereo 256k .mp3 via ffmpeg
                        CleanupCachePrefix(baseDir, cachePrefix);
                        string ffExe = (!string.IsNullOrEmpty(ffmpegDir) && File.Exists(Path.Combine(ffmpegDir, "ffmpeg.exe")))
                            ? Path.Combine(ffmpegDir, "ffmpeg.exe") : "ffmpeg";
                        var fpsi = new ProcessStartInfo();
                        fpsi.FileName = ffExe;
                        fpsi.Arguments = "-y -i " + QuoteArg(localPath) + " -vn -ar 48000 -ac 2 -b:a 256k " + QuoteArg(asciiMp3);
                        fpsi.UseShellExecute = false;
                        fpsi.CreateNoWindow = true;
                        int ffExit = -1;
                        using (var fp = Process.Start(fpsi)) {
                            if (fp != null) {
                                bool cancelledBeforeTrack = false;
                                lock (_lk) {
                                    if (Thread.VolatileRead(ref _gen) != myGen) {
                                        cancelledBeforeTrack = true;
                                    } else {
                                        _dlProc = fp;
                                    }
                                }
                                if (cancelledBeforeTrack) {
                                    try { if (!fp.HasExited) fp.Kill(); } catch {}
                                } else {
                                    bool ffDone = fp.WaitForExit(25000);
                                    if (!ffDone) { try { fp.Kill(); } catch {} }
                                    else { ffExit = fp.ExitCode; }
                                    lock (_lk) { if (_dlProc == fp) _dlProc = null; }
                                }
                            }
                        }
                        if (Thread.VolatileRead(ref _gen) != myGen) {
                            CleanupCachePrefix(baseDir, cachePrefix);
                            return;
                        }
                        if (ffExit != 0 || !File.Exists(asciiMp3) || new FileInfo(asciiMp3).Length < 512) {
                            CleanupCachePrefix(baseDir, cachePrefix);
                            _notices.Enqueue("Không đọc được bài hát này.");
                            return;
                        }
                        localPath = asciiMp3;
                    }
                } else if (isUrl && (low.Contains(".mp3") || low.Contains(".wav") || low.Contains("cdn.discordapp.com") || low.Contains("media.discordapp.net"))) {
                    string ext = low.Contains(".wav") ? ".wav" : ".mp3";
                    localPath = Path.Combine(baseDir, cachePrefix + ext);
                    const long kMaxDlBytes = 50L * 1024L * 1024L;
                    string finalUrl;
                    string dlErr;
                    if (!DownloadDirectAudio(query.Trim(), localPath, kMaxDlBytes, myGen, out finalUrl, out dlErr)) {
                        CleanupCachePrefix(baseDir, cachePrefix);
                        if (dlErr == "cancelled" || Thread.VolatileRead(ref _gen) != myGen) return;
                        if (dlErr == "file_too_large") {
                            _notices.Enqueue("File nhạc quá lớn (>50MB).");
                        } else if (dlErr.StartsWith("blocked_private_url:", StringComparison.Ordinal)) {
                            _notices.Enqueue("Link nhạc không hợp lệ hoặc trỏ về địa chỉ nội bộ.");
                        } else {
                            _notices.Enqueue("Tải bài hát chưa thành công.");
                        }
                        return;
                    }
                    if (Thread.VolatileRead(ref _gen) != myGen) {
                        CleanupCachePrefix(baseDir, cachePrefix);
                        return;
                    }
                    Uri titleUri;
                    if (string.IsNullOrEmpty(displayTitle) && Uri.TryCreate(finalUrl, UriKind.Absolute, out titleUri)) {
                        string fn = Path.GetFileName(titleUri.LocalPath);
                        if (!string.IsNullOrEmpty(fn)) resolvedTitle = fn;
                    }
                } else {
                    if (isUrl) {
                        string urlReason;
                        if (!IsPublicHttpUrl(query.Trim(), out urlReason)) {
                            _notices.Enqueue("Link nhạc không hợp lệ hoặc trỏ về địa chỉ nội bộ.");
                            return;
                        }
                    }
                    string cacheMp3 = Path.Combine(baseDir, cachePrefix + ".mp3");
                    string outTpl = Path.Combine(baseDir, cachePrefix + ".%(ext)s");
                    string[] attempts = isUrl
                        ? new[] { query.Trim() }
                        : new[] { "ytsearch1:" + query.Trim(), "scsearch1:" + query.Trim() };
                    string prefix = File.Exists(pyExe) ? "-m yt_dlp " : "";
                    string ffArg = (!string.IsNullOrEmpty(ffmpegDir) && Directory.Exists(ffmpegDir)) ? ("--ffmpeg-location " + QuoteArg(ffmpegDir) + " ") : "";
                    bool dlOk = false;
                    string gotTitle = "";

                    for (int ai = 0; ai < attempts.Length; ai++) {
                        if (Thread.VolatileRead(ref _gen) != myGen) {
                            CleanupCachePrefix(baseDir, cachePrefix);
                            return;
                        }
                        CleanupCachePrefix(baseDir, cachePrefix);
                        string target = attempts[ai];
                        string ytExtra = target.StartsWith("scsearch", StringComparison.OrdinalIgnoreCase)
                            ? ""
                            : "--js-runtimes node --remote-components ejs:github -f \"bestaudio/best\" ";

                        var psi = new ProcessStartInfo();
                        psi.FileName = File.Exists(pyExe) ? pyExe : "yt-dlp";
                        psi.Arguments = prefix + ytExtra + "-x --audio-format mp3 --audio-quality 2 --no-playlist --max-filesize 30M " + ffArg + "--print after_move:title -o " + QuoteArg(outTpl) + " -- " + QuoteArg(target);
                        psi.WorkingDirectory = baseDir;
                        psi.UseShellExecute = false;
                        psi.CreateNoWindow = true;
                        psi.RedirectStandardOutput = true;
                        psi.RedirectStandardError = true;
                        psi.StandardOutputEncoding = Encoding.UTF8;
                        psi.StandardErrorEncoding = Encoding.UTF8;
                        psi.EnvironmentVariables["PYTHONUTF8"] = "1";
                        psi.EnvironmentVariables["PYTHONIOENCODING"] = "utf-8";

                        var dl = new Process();
                        dl.StartInfo = psi;
                        if (!dl.Start()) continue;
                        bool cancelledBeforeTrack = false;
                        lock (_lk) {
                            if (Thread.VolatileRead(ref _gen) != myGen) {
                                cancelledBeforeTrack = true;
                            } else {
                                _dlProc = dl;
                            }
                        }
                        if (cancelledBeforeTrack) {
                            try { if (!dl.HasExited) dl.Kill(); } catch {}
                            try { dl.Dispose(); } catch {}
                            CleanupCachePrefix(baseDir, cachePrefix);
                            return;
                        }

                        var outBuf = new StringBuilder();
                        var errBuf = new StringBuilder();
                        dl.OutputDataReceived += (s, e) => { if (!string.IsNullOrEmpty(e.Data)) outBuf.AppendLine(e.Data); };
                        dl.ErrorDataReceived += (s, e) => { if (!string.IsNullOrEmpty(e.Data)) errBuf.AppendLine(e.Data); };
                        dl.BeginOutputReadLine();
                        dl.BeginErrorReadLine();

                        bool done = dl.WaitForExit(35000);
                        if (done) {
                            dl.WaitForExit();
                        } else {
                            try { dl.Kill(); } catch {}
                        }
                        int ec = done ? dl.ExitCode : -1;
                        lock (_lk) { if (_dlProc == dl) _dlProc = null; }
                        try { dl.Dispose(); } catch {}

                        if (Thread.VolatileRead(ref _gen) != myGen) {
                            CleanupCachePrefix(baseDir, cachePrefix);
                            return;
                        }
                        if (done && ec == 0 && File.Exists(cacheMp3)) {
                            dlOk = true;
                            gotTitle = outBuf.ToString().Trim();
                            break;
                        }
                    }

                    if (!dlOk) {
                        CleanupCachePrefix(baseDir, cachePrefix);
                        _notices.Enqueue("Không tìm thấy hoặc không tải được bài '" + query + "'.");
                        return;
                    }
                    localPath = cacheMp3;
                    if (gotTitle.Length > 0) {
                        string[] lines = gotTitle.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries);
                        if (lines.Length > 0) resolvedTitle = lines[lines.Length - 1].Trim();
                    }
                }

                if (resolvedTitle.Length > 72) resolvedTitle = resolvedTitle.Substring(0, 72) + "...";
                if (Thread.VolatileRead(ref _gen) != myGen) {
                    CleanupCachePrefix(baseDir, cachePrefix);
                    return;
                }

                string curEq;
                lock (_lk) { curEq = string.IsNullOrEmpty(_eq) ? "hifi" : _eq; }
                var rng = new Random(Environment.TickCount ^ myGen);
                long botUin = DeriveSignedMusicUin(baseDir, ymChannelId, Math.Abs(myGen) % 8, rng);
                var vpsi = new ProcessStartInfo();
                vpsi.FileName = voiceExe;
                vpsi.Arguments = "--play " + QuoteArg(ymChannelId) + " " + QuoteArg(botUin.ToString()) + " " + QuoteArg(localPath) + " " + vol + " " + (repeat ? "1" : "0") + " " + curEq;
                vpsi.WorkingDirectory = baseDir;
                vpsi.UseShellExecute = false;
                vpsi.CreateNoWindow = true;
                vpsi.RedirectStandardInput = true;
                vpsi.RedirectStandardOutput = true;
                vpsi.RedirectStandardError = true;
                if (!string.IsNullOrEmpty(ffmpegDir) && Directory.Exists(ffmpegDir)) {
                    string curPath = Environment.GetEnvironmentVariable("PATH") ?? "";
                    if (curPath.IndexOf(ffmpegDir, StringComparison.OrdinalIgnoreCase) < 0) {
                        vpsi.EnvironmentVariables["PATH"] = ffmpegDir + ";" + curPath;
                    }
                }
                vpsi.EnvironmentVariables["MW_FFMPEG_TIMEOUT_MS"] = "30000";

                var vp = new Process();
                vp.StartInfo = vpsi;
                if (!vp.Start()) {
                    _notices.Enqueue("Bật nhạc chưa thành công.");
                    return;
                }
                RegisterLocalMusicUid(baseDir, botUin, vp.Id);

                string playErr = "";
                bool playingOk = false;
                using (var waitEvt = new ManualResetEventSlim(false)) {
                    int waitDisposed = 0;
                    vp.OutputDataReceived += (s, e) => {
                        if (string.IsNullOrEmpty(e.Data)) return;
                        string ln = e.Data.Trim();
                        if (ln.StartsWith("PLAYING ")) {
                            playingOk = true;
                            if (Thread.VolatileRead(ref waitDisposed) == 0) { try { waitEvt.Set(); } catch {} }
                        } else if (ln.StartsWith("ERR ")) {
                            playErr = ln.Substring(4);
                            if (Thread.VolatileRead(ref waitDisposed) == 0) { try { waitEvt.Set(); } catch {} }
                        }
                    };
                    vp.ErrorDataReceived += (s, e) => {};
                    vp.BeginOutputReadLine();
                    vp.BeginErrorReadLine();

                    int waited = 0;
                    while (waited < 35000 && !playingOk && playErr.Length == 0 && !vp.HasExited) {
                        if (Thread.VolatileRead(ref _gen) != myGen) { playErr = "cancelled"; break; }
                        if (waitEvt.Wait(100)) break;
                        waited += 100;
                    }
                    Interlocked.Exchange(ref waitDisposed, 1);
                }

                if (!playingOk) {
                    try { if (!vp.HasExited) vp.Kill(); } catch {}
                    try { vp.Dispose(); } catch {}
                    if (playErr != "cancelled") {
                        string reasonTag = !string.IsNullOrEmpty(playErr) ? (" (" + playErr + ")") : " (timeout)";
                        _notices.Enqueue("Bật nhạc chưa thành công" + reasonTag + ", thử lại sau.");
                    }
                    return;
                }

                lock (_lk) {
                    if (Thread.VolatileRead(ref _gen) != myGen) {
                        try { if (!vp.HasExited) vp.Kill(); } catch {}
                        try { vp.Dispose(); } catch {}
                        return;
                    }
                    _voiceProc = vp;
                    _title = resolvedTitle;
                }
                _notices.Enqueue("Đã bật nhạc thành công: " + resolvedTitle + " (âm lượng " + vol + "%).");
            } catch {
                _notices.Enqueue("Bật nhạc chưa thành công, thử lại sau.");
            }
        });
        th.IsBackground = true;
        th.Start();
    }
}
'@
}

$script:PythonExe = ""
try {
    $pyCmd = Get-Command python -ErrorAction SilentlyContinue
    if ($pyCmd -and $pyCmd.Source -and (Test-Path $pyCmd.Source)) { $script:PythonExe = $pyCmd.Source }
} catch {}
if (-not $script:PythonExe) {
    foreach ($pyCand in @(
        (Join-Path $env:LOCALAPPDATA "Programs\Python\Python313\python.exe"),
        "C:\Users\PC\AppData\Local\Programs\Python\Python313\python.exe",
        "C:\Python313\python.exe",
        "C:\Program Files\Python313\python.exe"
    )) {
        if ($pyCand -and (Test-Path $pyCand)) { $script:PythonExe = $pyCand; break }
    }
}
$script:FfmpegDir = ""
try {
    $ffCmd = Get-Command ffmpeg -ErrorAction SilentlyContinue
    if ($ffCmd -and $ffCmd.Source) { $script:FfmpegDir = Split-Path -Parent $ffCmd.Source }
} catch {}

function Get-CurrentYouMeChannel() {
    if ($script:HeadlessAiActive -and [MwHeadlessAiFollower]::IsAlive()) {
        $hCh = [MwHeadlessAiFollower]::GetYouMeChannel()
        if ($hCh) { return $hCh }
    }
    $lua = @'
local ch = ''
if GYouMeVoiceMgr then
  local rAll, rTeam, rCur = '', '', ''
  if GYouMeVoiceMgr.getGameALLVocieRoomId then
    local ok, r = pcall(function() return GYouMeVoiceMgr:getGameALLVocieRoomId() end)
    if ok and r and tostring(r) ~= '' then rAll = tostring(r) end
  end
  if GYouMeVoiceMgr.getGameTeamVocieRoomId then
    local ok, r = pcall(function() return GYouMeVoiceMgr:getGameTeamVocieRoomId() end)
    if ok and r and tostring(r) ~= '' then rTeam = tostring(r) end
  end
  if GYouMeVoiceMgr.getRoomID then
    local ok, r = pcall(function() return GYouMeVoiceMgr:getRoomID() end)
    if ok and r and tostring(r) ~= '' then rCur = tostring(r) end
  end
  local function isIn(id)
    if id == '' or not GYouMeVoiceMgr.isInChannel then return false end
    local ok, v = pcall(function() return GYouMeVoiceMgr:isInChannel(id) end)
    return ok and (v == 1 or v == true)
  end
  -- Uu tien dung kenh loa ma MiniGameApp dang thuc su nghe (Team / All / Current)
  if isIn(rTeam) then ch = rTeam
  elseif isIn(rAll) then ch = rAll
  elseif isIn(rCur) then ch = rCur
  else
    -- Loa phong chua vao kenh -> tu dong mo kenh All + bo tat tieng loa de nghe ngay
    if GYouMeVoiceMgr.joinGameAllRoom then pcall(function() GYouMeVoiceMgr:joinGameAllRoom() end) end
    if GYouMeVoiceMgr.setOutputToSpeaker then pcall(function() GYouMeVoiceMgr:setOutputToSpeaker(true) end) end
    if GYouMeVoiceMgr.setSpeakerMute then pcall(function() GYouMeVoiceMgr:setSpeakerMute(false) end) end
    if GYouMeVoiceMgr.setVolume then pcall(function() GYouMeVoiceMgr:setVolume(100) end) end
    if rAll ~= '' then ch = rAll elseif rCur ~= '' then ch = rCur end
  end
end
if ch == '' and ClientCurGame and ClientCurGame.getHostUin then
  local ok, h = pcall(function() return ClientCurGame:getHostUin() end)
  if ok and tonumber(h) and tonumber(h) > 1000 then
    ch = tostring(tonumber(h)) .. '_229546948ed9bc3008943cfed67b91e7'
  end
end
return ch
'@
    $r = Invoke-IpcEval $lua
    if ($r -and $r.ok -and $r.result) { return ([string]$r.result).Trim() }
    return ""
}

$script:MusicDirs = @(
    (Join-Path $script:BridgeDir "music"),
    (Join-Path $env:USERPROFILE "Downloads"),
    (Join-Path $env:USERPROFILE "Music")
)
$script:LastLocalTrackIdx = -1

function Format-TrackDisplayName([string]$baseName) {
    $s = $baseName
    $s = $s -replace '\s*\(\d+\)\s*$', ''
    $s = $s -replace '\s*-\s*YouTube\s*$', ''
    $s = $s -replace '\s*[\[\(](?:OFFICIAL\s+(?:MUSIC\s+VIDEO|MV|AUDIO|LYRIC\s+VIDEO)|MV\s+LYRIC)[\]\)]', ''
    $s = $s -replace '\s*-\s*(?:OFFICIAL\s+(?:MUSIC\s+VIDEO|MV|AUDIO)|MV\s+LYRIC)\s*', ' - '
    $s = ($s -replace '\s{2,}', ' ').Trim(' ', '-', '_')
    if ($s.Length -gt 48) { $s = $s.Substring(0, 48).Trim() + "..." }
    return $s
}

function Get-LocalMusicTracks() {
    $list = New-Object System.Collections.Generic.List[hashtable]
    $seenKey = New-Object System.Collections.Generic.HashSet[string]
    foreach ($dir in $script:MusicDirs) {
        if (-not (Test-Path $dir)) { continue }
        $files = Get-ChildItem -Path $dir -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -match '^\.(mp3|wav|m4a|flac|ogg|aac)$' } |
            Sort-Object Name
        foreach ($f in $files) {
            $disp = Format-TrackDisplayName $f.BaseName
            $dedup = ((Remove-Diacritics $disp).ToLower() -replace '[^a-z0-9]', '')
            if ($dedup -and $seenKey.Add($dedup)) {
                $list.Add(@{
                    idx  = $list.Count + 1
                    path = $f.FullName
                    name = $disp
                    norm = ((Remove-Diacritics $f.BaseName).ToLower() -replace '[^a-z0-9 ]', ' ' -replace '\s+', ' ').Trim()
                })
            }
        }
    }
    return $list
}

function Get-LocalMusicListLines() {
    $tracks = Get-LocalMusicTracks
    if ($tracks.Count -eq 0) { return @("Khong co file nhac nao trong Downloads.") }
    $lines = New-Object System.Collections.Generic.List[string]
    $cur = "[Nhac Downloads ($($tracks.Count))] "
    foreach ($t in $tracks) {
        $item = "$($t.idx). $($t.name)"
        if (($cur.Length + $item.Length + 3) -gt 175) {
            $lines.Add($cur.TrimEnd(' ', '|'))
            $cur = $item + " | "
        } else {
            $cur += $item + " | "
        }
    }
    if ($cur.Trim(' ', '|')) { $lines.Add($cur.TrimEnd(' ', '|')) }
    $lines.Add("Goi: /ai nhac <so 1-$($tracks.Count) hoac ten bai> | /ai doi bai | /ai tat nhac")
    return $lines.ToArray()
}

function Resolve-LocalMusicTrack([string]$query) {
    $tracks = Get-LocalMusicTracks
    if ($tracks.Count -eq 0) { return $null }
    $q = $query.Trim()
    $qNorm = ((Remove-Diacritics $q).ToLower() -replace '[^a-z0-9 ]', ' ' -replace '\s+', ' ').Trim()
    if (-not $qNorm) { return $null }
    if ($qNorm -match '^(?:random|ngau nhien|bat ky|bat ki|ngau|gi cung duoc)$') {
        $pick = $tracks[(Get-Random -Maximum $tracks.Count)]
        $script:LastLocalTrackIdx = $pick.idx - 1
        return $pick
    }
    if ($qNorm -match '^(?:next|tiep|doi bai|bai tiep|ke tiep)$') {
        $nextIdx = ($script:LastLocalTrackIdx + 1) % $tracks.Count
        $script:LastLocalTrackIdx = $nextIdx
        return $tracks[$nextIdx]
    }
    if ($qNorm -match '^(?:bai\s+|so\s+)?(\d{1,2})$') {
        $num = [int]$Matches[1]
        if ($num -ge 1 -and $num -le $tracks.Count) {
            $script:LastLocalTrackIdx = $num - 1
            return $tracks[$num - 1]
        }
    }
    $qNoSp = $qNorm -replace ' ', ''
    $qToks = @($qNorm -split ' ' | Where-Object { $_.Length -ge 1 })
    $best = $null
    $bestScore = 0
    foreach ($t in $tracks) {
        $tn = $t.norm
        $tNoSp = $tn -replace ' ', ''
        $score = 0
        if ($tn -eq $qNorm -or ($qNoSp.Length -ge 2 -and $tNoSp -eq $qNoSp)) { $score = 500 }
        elseif ($qNorm.Length -ge 2 -and $tn.Contains($qNorm)) { $score = 400 }
        elseif ($qNoSp.Length -ge 3 -and $tNoSp.Contains($qNoSp)) { $score = 360 }
        elseif ($qToks.Count -gt 0) {
            $hit = 0
            foreach ($tk in $qToks) { if ($tn.Contains($tk)) { $hit++ } }
            if ($hit -eq $qToks.Count) { $score = 320 }
            elseif ($hit -gt 0 -and ($hit * 2) -ge $qToks.Count) { $score = 180 + $hit * 25 }
        }
        if ($score -gt $bestScore) {
            $bestScore = $score
            $best = $t
        }
    }
    if ($best -and $bestScore -ge 180) {
        $script:LastLocalTrackIdx = $best.idx - 1
        return $best
    }
    return $null
}

function Test-AnyMusicPlaying {
    if ([MwMusicPlayer]::IsPlaying()) { return $true }
    try {
        $ext = Get-CimInstance Win32_Process -Filter "Name='mw_voice.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -like '*--play*' }
        if ($ext) { return $true }
    } catch {}
    return $false
}

function Stop-AllAiMusic {
    $killed = 0
    if ([MwMusicPlayer]::IsPlaying()) { $killed++ }
    try { [MwMusicPlayer]::Stop() } catch {}
    try {
        $extPlays = @(Get-CimInstance Win32_Process -Filter "Name='mw_voice.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -like '*--play*' })
        foreach ($ep in $extPlays) {
            try {
                $epProc = $null
                try { $epProc = [System.Diagnostics.Process]::GetProcessById([int]$ep.ProcessId) } catch {}
                if ($epProc) {
                    try { if (-not $epProc.HasExited) { $epProc.Kill() } } catch {}
                    try { [void]$epProc.WaitForExit(500) } catch {}
                    try { $epProc.Dispose() } catch {}
                } else {
                    Stop-Process -Id $ep.ProcessId -Force -ErrorAction SilentlyContinue
                }
                $killed++
            } catch {}
        }
    } catch {}
    try { [MwAiVoiceRunner]::PruneLocalGuardUids($script:BridgeDir) } catch {}
    return $killed
}

function Start-AiRoomMusic([string]$rawQuery, [int]$vol = 45, [bool]$repeat = $true) {
    $q = $rawQuery.Trim()
    # Tach vol/am luong va noloop neu con dinh trong ten bai hat (vd: "tuy am vol 10", "hong kong 30%")
    if ($q -match '(?i)(?:^|\s)(?:vol(?:ume)?|am\s*luong|âm\s*lượng)\s*[:=]?\s*(\d{1,3})\s*%?(?=\s|$)') {
        $vol = [int]$Matches[1]
        $q = ($q -replace '(?i)(?:^|\s)(?:vol(?:ume)?|am\s*luong|âm\s*lượng)\s*[:=]?\s*\d{1,3}\s*%?(?=\s|$)', ' ').Trim()
    } elseif ($q -match '(?i)\s+(\d{1,3})%$') {
        $vol = [int]$Matches[1]
        $q = ($q -replace '(?i)\s+\d{1,3}%$', '').Trim()
    }
    if ($q -match '(?i)\b(noloop|once|khong\s*lap|không\s*lặp)\b') {
        $repeat = $false
        $q = ($q -replace '(?i)\b(noloop|once|khong\s*lap|không\s*lặp)\b', ' ').Trim()
    }
    $q = ($q -replace '\s{2,}', ' ').Trim()
    if (-not $q) { return "Thiếu tên bài hát cần bật." }
    $ymChan = Get-CurrentYouMeChannel
    if (-not $ymChan) { return "Chưa vào phòng nên chưa bật được nhạc." }
    $vol = [Math]::Max(0, [Math]::Min(100, $vol))
    $curEq = [MwMusicPlayer]::GetEq()

    $isUrl = ($q -match '^https?://')
    if (-not $isUrl -and -not (Test-Path -LiteralPath $q -PathType Leaf)) {
        $localTrack = Resolve-LocalMusicTrack $q
        if ($localTrack) {
            [MwMusicPlayer]::PlayAsync($ymChan, $localTrack.path, $vol, $repeat, $script:BridgeDir, $script:PythonExe, $script:FfmpegDir, $localTrack.name)
            $null = Write-BridgeLog "[MUSIC] play LOCAL #$($localTrack.idx) '$($localTrack.name)' file='$($localTrack.path)' ch=$ymChan vol=$vol eq=$curEq repeat=$repeat"
            return ""
        }
    }

    [MwMusicPlayer]::PlayAsync($ymChan, $q, $vol, $repeat, $script:BridgeDir, $script:PythonExe, $script:FfmpegDir, "")
    $null = Write-BridgeLog "[MUSIC] play ONLINE query='$q' ch=$ymChan vol=$vol eq=$curEq repeat=$repeat"
    return "Đang tìm bài '$q'..."
}

# === TRA CUU / DO TIM MANG SONG SONG C# (0-key, 0-429: Brave + Bing News + Wiki + wttr.in cung luc ~700ms) ===
if (-not ([System.Management.Automation.PSTypeName]'MwFastWeb').Type) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Net;
using System.Text;
using System.Threading;

public static class MwFastWeb {
    public static string GetOne(string url, int timeoutMs, string ua) {
        if (string.IsNullOrEmpty(url)) return "";
        try {
            var req = (HttpWebRequest)WebRequest.Create(url);
            req.Method = "GET";
            req.Timeout = timeoutMs;
            req.ReadWriteTimeout = timeoutMs;
            req.UserAgent = ua;
            req.AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate;
            using (var resp = req.GetResponse())
            using (var sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8)) {
                return sr.ReadToEnd();
            }
        } catch {
            return "";
        }
    }

    public static string[] FetchParallel(string[] urls, string[] uas, int timeoutMs) {
        int n = urls.Length;
        var res = new string[n];
        var threads = new Thread[n];
        for (int i = 0; i < n; i++) {
            int idx = i;
            res[idx] = "";
            if (string.IsNullOrEmpty(urls[idx])) continue;
            threads[idx] = new Thread(() => {
                res[idx] = GetOne(urls[idx], timeoutMs, uas[idx]);
            });
            threads[idx].IsBackground = true;
            threads[idx].Start();
        }
        int deadline = Environment.TickCount + timeoutMs + 250;
        for (int i = 0; i < n; i++) {
            if (threads[i] != null) {
                int rem = Math.Max(50, deadline - Environment.TickCount);
                threads[i].Join(rem);
            }
        }
        return res;
    }
}
'@
}

$script:WebSearchCache = @{}
function Get-LiveWebSnippets([string]$query) {
    $q = $query.Trim()
    if (-not $q) { return "" }
    $ck = $q.ToLower()
    $now = [DateTime]::UtcNow
    if ($script:WebSearchCache.ContainsKey($ck) -and ($now - $script:WebSearchCache[$ck].ts).TotalSeconds -lt 180.0) {
        return $script:WebSearchCache[$ck].text
    }
    $qNorm = (Remove-Diacritics $ck)
    $enc = [Uri]::EscapeDataString($q)
    $uaWeb = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/131.0 Safari/537.36"

    $wtUrl = ""
    if ($qNorm -match '(?:thoi\s*tiet|nhiet\s*do|troi\s+o)\s+(.+)$') {
        $city = ($Matches[1] -replace '(?:hom nay|hien tai|bay gio|\?)$', '').Trim()
        if ($city) {
            $cityMap = @{
                'ha noi' = 'Hanoi'; 'hn' = 'Hanoi'; 'sai gon' = 'Ho+Chi+Minh+City'; 'sg' = 'Ho+Chi+Minh+City';
                'tphcm' = 'Ho+Chi+Minh+City'; 'tp hcm' = 'Ho+Chi+Minh+City'; 'ho chi minh' = 'Ho+Chi+Minh+City';
                'da nang' = 'Da+Nang,Vietnam'; 'hai phong' = 'Haiphong,Vietnam'; 'can tho' = 'Can+Tho,Vietnam';
                'nha trang' = 'Nha+Trang,Vietnam'; 'da lat' = 'Dalat,Vietnam'; 'hue' = 'Hue,Vietnam'
            }
            $wtCity = if ($cityMap.ContainsKey($city)) { $cityMap[$city] } else { [Uri]::EscapeDataString($city + ",Vietnam") }
            $wtUrl = "https://wttr.in/${wtCity}?format=%l:+%t+%C+(do+am+%h,+gio+%w)&lang=vi"
        }
    }
    $brUrl = "https://search.brave.com/search?q=$enc&safesearch=off"
    $bnUrl = "https://www.bing.com/news/search?q=$enc&format=rss&mkt=vi-VN"
    $wkUrl = if ($qNorm -match '\b(la ai|la gi|o dau|lich su|tieu su|wiki|nam nao|ai la|thu do)\b') {
        "https://vi.wikipedia.org/w/api.php?action=query&list=search&srsearch=$enc&srlimit=2&format=json"
    } else { "" }

    # Goi song song toi da 4 nguon cung luc, tong tre = nguon cham nhat (<= 2.2s)
    $fetched = [MwFastWeb]::FetchParallel([string[]]@($wtUrl, $brUrl, $bnUrl, $wkUrl), [string[]]@("curl/8.0", $uaWeb, $uaWeb, "mw-ai-bridge/1.0"), 2200)
    $w = $fetched[0]; $brHtml = $fetched[1]; $bXml = $fetched[2]; $wRaw = $fetched[3]

    $bits = New-Object System.Collections.Generic.List[string]
    if ($w -and $w.Length -lt 140 -and $w -notmatch 'Unknown location|Sorry') {
        $bits.Add("[ThoiTiet] " + ($w -replace '[\u2600-\u27BF\uD83C-\uDBFF\uDC00-\uDFFF]', '' -replace '\s+', ' ').Trim())
    }
    if ($brHtml) {
        try {
            $tMatches = [regex]::Matches($brHtml, 'class="title[^"]*"[^>]*>(.*?)</div>', 'Singleline')
            $dMatches = [regex]::Matches($brHtml, 'class="content[^"]*desktop-default-regular[^"]*"[^>]*>(.*?)</div>', 'Singleline')
            $maxB = [Math]::Min(4, [Math]::Max($tMatches.Count, $dMatches.Count))
            for ($bi = 0; $bi -lt $maxB; $bi++) {
                $t = if ($bi -lt $tMatches.Count) { ([System.Net.WebUtility]::HtmlDecode(($tMatches[$bi].Groups[1].Value -replace '<[^>]+>', '')) -replace '\s+', ' ').Trim() } else { "" }
                $d = if ($bi -lt $dMatches.Count) { ([System.Net.WebUtility]::HtmlDecode(($dMatches[$bi].Groups[1].Value -replace '<[^>]+>', '')) -replace '\s+', ' ').Trim() } else { "" }
                if ($t -or $d) { $bits.Add("[Web] $t — $d") }
            }
        } catch {}
    }
    if ($bXml) {
        try {
            $x = [xml]$bXml
            foreach ($it in @($x.rss.channel.item | Select-Object -First 3)) {
                $t = ([System.Net.WebUtility]::HtmlDecode(([string]$it.title -replace '<[^>]+>', '')) -replace '\s+', ' ').Trim()
                $d = ([System.Net.WebUtility]::HtmlDecode(([string]$it.description -replace '<[^>]+>', '')) -replace '\s+', ' ').Trim()
                if ($t) { $bits.Add("[Tin] $t — $d") }
            }
        } catch {}
    }
    if ($wRaw) {
        try {
            $wj = $wRaw | ConvertFrom-Json
            foreach ($it in @($wj.query.search | Select-Object -First 2)) {
                $sn = ([System.Net.WebUtility]::HtmlDecode(([string]$it.snippet -replace '<[^>]+>', '')) -replace '\s+', ' ').Trim()
                if ($it.title -and $sn) { $bits.Add("[Wiki] $($it.title): $sn") }
            }
        } catch {}
    }

    $joined = ($bits -join "`n")
    if ($joined.Length -gt 1400) { $joined = $joined.Substring(0, 1400) }
    if ($script:WebSearchCache.Count -gt 40) { $script:WebSearchCache.Clear() }
    $script:WebSearchCache[$ck] = @{ ts = $now; text = $joined }
    return $joined
}

function Test-IsUnaccentedVnReply([string]$s) {
    if (-not $s) { return $false }
    $t = $s.Trim()
    if ($t.Length -lt 12) { return $false }
    if ($t -cmatch '[^\x00-\x7F]') { return $false }
    $hits = [regex]::Matches($t.ToLower(), '\b(chao|khong|duoc|phong|minh|nha|nhe|choi|nguoi|lam|ban|ong|anh|vua|roi|nay|day|len|xuong|vao|cua|voi|cho|hay|can|tieng|noi|xong|dang|rat|qua|tai|sao|the|nao|biet|muon|thich|ngay|gio|tuan|tuy|neu|thi|ma|da|se|cung|moi|het|nhieu|chut|nhanh|cham|luon|chua|dau|nhi|chu|gi|di|ve|o|ra)\b')
    return ($hits.Count -ge 2)
}

function Invoke-LiveWebSearchAnswer([string]$query, [string]$callerName, [bool]$isOwner) {
    $snips = Get-LiveWebSnippets $query
    if (-not $snips) { return "Không tìm thấy kết quả nào trên mạng cho '$query'." }
    $sys = 'Bạn là công cụ tổng hợp kết quả tìm kiếm web. Hôm nay là ' + (Get-Date -Format 'dd/MM/yyyy HH:mm') + '. Tóm tắt trực tiếp kết quả từ DỮ LIỆU MẠNG (nêu rõ tên, con số, gợi ý cụ thể) bằng 1-2 câu tiếng Việt CÓ ĐẦY ĐỦ DẤU thanh điệu <= 165 ký tự. TUYỆT ĐỐI CẤM viết không dấu, KHÔNG từ chối, KHÔNG bảo hỏi chuyện khác, KHÔNG markdown, KHÔNG emoji. Chỉ trả về JSON: {"reply":"..."}.'
    $usr = "TỪ KHÓA TÌM KIẾM: $query`nDỮ LIỆU MẠNG:`n$snips`n(BẮT BUỘC trả lời bằng tiếng Việt CÓ ĐẦY ĐỦ DẤU)"
    $models = @()
    $qN = (Remove-Diacritics $query.ToLower())
    $skipGem = ($qN -match '\b(hen\s*tai|hentai|18\+|sex|jav|porn|xxx|phim\s*nguoi\s*lon)\b')
    if ($ApiKey -and (-not $skipGem)) { $models += "gemini:gemini-3.5-flash-lite" }
    if ($KeyThk) { $models += "tokenharbor:deepseek-v4.1-flash:free" }
    if ($ApiKey -and (-not $skipGem)) { $models += "gemini:gemini-3-flash-preview" }
    $refusalRx = '(?i)(khong co thong tin|không có thông tin|vui long hoi|vui lòng hỏi|khong the ho tro|không thể hỗ trợ|khong ho tro|không hỗ trợ|noi dung khac|nội dung khác|chinh sach|chính sách)'
    foreach ($m in $models) {
        try {
            $raw = Invoke-LlmRawText $m $sys $usr 180 0.3 2600 0 1
            if ($raw) {
                $ans = $raw
                try {
                    $j = ($raw -replace '^```json\s*|\s*```$', '').Trim() | ConvertFrom-Json
                    if ($j -and $j.reply) { $ans = [string]$j.reply }
                } catch {}
                $clean = (($ans -replace '[\r\n]+', ' ' -replace '\*\*|`|\$', '') -replace '\s+', ' ').Trim()
                if ($clean.Length -gt 4 -and $clean -notmatch '^\{' -and $clean -notmatch $refusalRx -and (-not (Test-IsUnaccentedVnReply $clean))) { return $clean }
            }
        } catch {}
    }
    $topLines = @($snips -split "`n" | Select-Object -First 2 | ForEach-Object { ($_ -replace '^\[(Web|Tin|Wiki|ThoiTiet)\]\s*', '').Trim() })
    $fallback = ($topLines -join " | ")
    if ($fallback.Length -gt 165) { $fallback = $fallback.Substring(0, 162) + "..." }
    return $fallback
}

function Get-ChatStats() {
    if ($script:HeadlessAiActive) {
        if ($script:HeadlessChatCounts.Count -gt 0) {
            $topH = @($script:HeadlessChatCounts.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 3 | ForEach-Object { "$($_.Key) ($($_.Value) tin)" })
            if ($topH.Count -gt 0) { return "Top chat phong: $($topH -join ', ')" }
        }
        return "Chua co du lieu chat trong phong."
    }
    $lua = @'
local list = RoomInteractiveData and RoomInteractiveData.chatMsg or {}
local cnt = {}
for i = 1, #list do
  local m = list[i]
  if type(m) == 'table' and m.type ~= 'sys_msg' and m.speaker and m.speaker ~= '' then
    cnt[m.speaker] = (cnt[m.speaker] or 0) + 1
  end
end
local arr = {}
for k, v in pairs(cnt) do arr[#arr+1] = { k = k, v = v } end
table.sort(arr, function(a, b) return a.v > b.v end)
local out = {}
for i = 1, math.min(3, #arr) do
  out[#out+1] = arr[i].k .. ' (' .. arr[i].v .. ' tin)'
end
return table.concat(out, ', ')
'@
    $r = Invoke-IpcEval $lua
    if ($r -and $r.ok -and $r.result) { return "Top chat phong: $($r.result)" }
    return "Chua co du lieu chat trong phong."
}

function Get-RecentRoomChat() {
    if ($script:HeadlessAiActive) {
        if ($script:HeadlessChatHistory.Count -gt 0) {
            $nH = $script:HeadlessChatHistory.Count
            $stH = [Math]::Max(0, $nH - 8)
            return (($script:HeadlessChatHistory.GetRange($stH, $nH - $stH)) -join "`n")
        }
        return "(khong co)"
    }
    $lua = @'
local list = RoomInteractiveData and RoomInteractiveData.chatMsg or {}
local out = {}
for i = math.max(1, #list - 7), #list do
  local m = list[i]
  if type(m) == 'table' and m.type ~= 'sys_msg' and type(m.content) == 'string' then
    local c = m.content:gsub('#c%x%x%x%x%x%x', ''):gsub('#[A-Za-z]%d*', ''):gsub('[\r\n]', ' ')
    out[#out+1] = '[CHAT ' .. tostring(m.uin or 0) .. '=' .. tostring(m.speaker or '') .. ']: ' .. c
  end
end
return table.concat(out, '\n')
'@
    $r = Invoke-IpcEval $lua
    if ($r -and $r.ok -and $r.result) { return [string]$r.result }
    return "(khong co)"
}

# --- C# Parallel Hedged LLM Racer (Gemini 3.5 Flash Lite || DeepSeek v4.1 Flash — ai nhanh hon tra ve truoc) ---
if (-not ([System.Management.Automation.PSTypeName]'MwFastLlm').Type) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Net;
using System.Text;
using System.Threading;

public sealed class MwRaceResult {
    public string WinnerSpec = "";
    public string RawBody = "";
    public int WinnerStatus = 0;
    public int ElapsedMs = 0;
    public string[] Errors = new string[0];
}

public static class MwFastLlm {
    private static string PostOne(string url, string hdrName, string hdrVal, byte[] bodyBytes, int timeoutMs, out int statusCode, out string errMsg) {
        statusCode = 0;
        errMsg = "";
        for (int attempt = 0; attempt < 2; attempt++) {
            statusCode = 0;
            errMsg = "";
            HttpWebRequest req = null;
            try {
                req = (HttpWebRequest)WebRequest.Create(url);
                req.Method = "POST";
                req.KeepAlive = (attempt == 0);
                req.ServicePoint.ConnectionLeaseTimeout = 20000;
                req.ServicePoint.Expect100Continue = false;
                req.ContentType = "application/json; charset=utf-8";
                req.AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate;
                req.Headers.Add(hdrName, hdrVal);
                req.Timeout = timeoutMs;
                req.ReadWriteTimeout = timeoutMs;
                req.ContentLength = bodyBytes.Length;
                using (var rs = req.GetRequestStream()) {
                    rs.Write(bodyBytes, 0, bodyBytes.Length);
                }
                using (var resp = (HttpWebResponse)req.GetResponse()) {
                    statusCode = (int)resp.StatusCode;
                    using (var sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8)) {
                        return sr.ReadToEnd();
                    }
                }
            } catch (WebException wex) {
                try {
                    var hresp = wex.Response as HttpWebResponse;
                    if (hresp != null) { statusCode = (int)hresp.StatusCode; hresp.Close(); }
                } catch {}
                string wm = wex.Message ?? "";
                bool stale = (attempt == 0 && statusCode == 0 && (
                    wex.Status == WebExceptionStatus.KeepAliveFailure ||
                    wex.Status == WebExceptionStatus.ConnectionClosed ||
                    wm.IndexOf("kept alive", StringComparison.OrdinalIgnoreCase) >= 0 ||
                    wm.IndexOf("underlying connection was closed", StringComparison.OrdinalIgnoreCase) >= 0
                ));
                if (stale) continue;
                errMsg = statusCode > 0 ? ("HTTP " + statusCode) : wm;
                return null;
            } catch (Exception ex) {
                errMsg = ex.Message;
                return null;
            }
        }
        return null;
    }

    public static MwRaceResult RaceParallel(
        string[] specs, string[] urls, string[] hdrNames, string[] hdrVals, string[] jsonBodies,
        int staggerMs, int timeoutMs
    ) {
        int n = specs.Length;
        var res = new MwRaceResult();
        res.Errors = new string[n];
        if (n == 0) return res;
        var sw = System.Diagnostics.Stopwatch.StartNew();
        var doneEvt = new ManualResetEventSlim(false);
        int finished = 0;
        int won = 0;

        for (int i = 0; i < n; i++) {
            int idx = i;
            byte[] b = Encoding.UTF8.GetBytes(jsonBodies[idx]);
            var th = new Thread(() => {
                if (idx > 0 && staggerMs > 0) {
                    if (doneEvt.Wait(staggerMs * idx)) return;
                }
                int sc;
                string err;
                string txt = PostOne(urls[idx], hdrNames[idx], hdrVals[idx], b, timeoutMs, out sc, out err);
                if (!string.IsNullOrEmpty(txt) && sc >= 200 && sc < 300) {
                    if (Interlocked.CompareExchange(ref won, 1, 0) == 0) {
                        res.WinnerSpec = specs[idx];
                        res.RawBody = txt;
                        res.WinnerStatus = sc;
                        doneEvt.Set();
                    }
                } else {
                    res.Errors[idx] = specs[idx] + " -> " + (string.IsNullOrEmpty(err) ? ("HTTP " + sc) : err);
                }
                if (Interlocked.Increment(ref finished) == n) {
                    doneEvt.Set();
                }
            });
            th.IsBackground = true;
            th.Start();
        }
        doneEvt.Wait(timeoutMs + Math.Max(0, staggerMs) * Math.Max(0, n - 1) + 400);
        sw.Stop();
        res.ElapsedMs = (int)sw.ElapsedMilliseconds;
        return res;
    }
}
'@
}

# --- Cong toc do + thu lai: mot cho duy nhat moi request Gemini di qua ---
$script:ApiCalls = New-Object System.Collections.Generic.Queue[datetime]
$script:AskCache = @{}          # cau hoi da tra loi -> khong ton request nao
$script:AskCacheMax = 300
# PowerShell boc loi thanh MethodInvocationException -> StatusCode nam trong InnerException.
# Khong unwrap thi $code luon = 0 va buoc thu lai 429 khong bao gio chay.
function Get-HttpStatus($ex) {
    $e = $ex
    $guard = 0
    while ($e -and $guard -lt 6) {
        try { if ($e.Response -and $e.Response.StatusCode) { return [int]$e.Response.StatusCode } } catch {}
        $e = $e.InnerException
        $guard++
    }
    return 0
}
function Test-ApiBudget {
    $now = [DateTime]::UtcNow
    while ($script:ApiCalls.Count -gt 0 -and ($now - $script:ApiCalls.Peek()).TotalSeconds -gt 60) { [void]$script:ApiCalls.Dequeue() }
    if ($script:ApiCalls.Count -ge $RpmWindow) { return $false }
    [void]$script:ApiCalls.Enqueue($now)
    return $true
}

function Invoke-HttpJsonPost([string]$url, [hashtable]$headers, [string]$bodyJson, [int]$timeoutMs = 5000, [string]$label = "api", [int]$maxTries = 1) {
    if (-not (Test-ApiBudget)) { throw "RATE_GATE: da cham tran $RpmWindow request/phut." }
    $bytes = [Text.Encoding]::UTF8.GetBytes($bodyJson)
    if ($maxTries -lt 1) { $maxTries = 1 }
    for ($try = 0; $try -lt $maxTries; $try++) {
        $req = [Net.HttpWebRequest]::Create($url)
        $req.Method = "POST"
        $req.KeepAlive = ($try -eq 0)
        $req.ServicePoint.ConnectionLeaseTimeout = 8000
        $req.ContentType = "application/json; charset=utf-8"
        foreach ($h in $headers.GetEnumerator()) { $req.Headers.Add([string]$h.Key, [string]$h.Value) }
        $req.Timeout = $timeoutMs
        $req.ReadWriteTimeout = $timeoutMs
        $req.ContentLength = $bytes.Length
        $rs = $req.GetRequestStream()
        try {
            $rs.Write($bytes, 0, $bytes.Length)
        } finally {
            $rs.Close()
        }
        try { $resp = $req.GetResponse() }
        catch {
            $code = Get-HttpStatus $_.Exception
            $errMsg = [string]$_.Exception.Message
            try { if ($_.Exception.Response) { $_.Exception.Response.Close() } } catch {}
            if ($try -eq 0 -and ($errMsg -match 'kept alive|ConnectionClosed|KeepAliveFailure|underlying connection was closed')) {
                Write-BridgeLog "[API-RETRY] $label stale keep-alive -> retry fresh socket"
                if ($maxTries -lt 2) { $maxTries = 2 }
                continue
            }
            if (($code -eq 429 -or $code -eq 503) -and $try -lt ($maxTries - 1)) {
                Write-BridgeLog "[API-RETRY] $label HTTP $code try=$try"
                Start-Sleep -Milliseconds (300 + (Get-Random -Maximum 200))
                continue
            }
            throw
        }
        $txt = ""
        try {
            $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
            try { $txt = $sr.ReadToEnd() } finally { $sr.Close() }
        } finally {
            $resp.Close()
        }
        return ($txt | ConvertFrom-Json)
    }
}

function Invoke-GeminiJsonPost([string]$modelName, [string]$bodyJson, [int]$timeoutMs = 5000, [int]$maxTries = 1) {
    $u = "https://generativelanguage.googleapis.com/v1beta/models/${modelName}:generateContent"
    return Invoke-HttpJsonPost $u @{ "x-goog-api-key" = $ApiKey } $bodyJson $timeoutMs $modelName $maxTries
}

# --- Cac nha cung cap dung chung shape OpenAI /chat/completions ---
function Invoke-OpenAiChat([string]$baseUrl, [string]$apiKey, [string]$bodyJson, [int]$timeoutMs = 5000, [string]$label = "openai", [int]$maxTries = 1) {
    $u = ($baseUrl.TrimEnd('/')) + "/chat/completions"
    return Invoke-HttpJsonPost $u @{ "Authorization" = "Bearer $apiKey" } $bodyJson $timeoutMs $label $maxTries
}

# Mot cua duy nhat ho tro hybrid multi-provider (gemini:model | tokenharbor:model | active provider).
function Invoke-LlmRawText([string]$modelSpec, [string]$sysText, [string]$userText, [int]$maxTokens, [double]$temp, [int]$timeoutMs, [int]$thinking = -1, [int]$maxTries = 1) {
    $useProv = $Provider
    $model = $modelSpec
    if ($modelSpec -match '^(gemini|tokenharbor|openai|groq|openrouter|ollama):(.+)$') {
        $useProv = $Matches[1]
        $model = $Matches[2]
    }
    if ($useProv -eq "gemini") {
        $genCfg = @{
            temperature = $temp
            maxOutputTokens = [Math]::Max($maxTokens, 220)
            responseMimeType = "application/json"
        }
        # Chi dat thinkingBudget cho model ho tro (gemini-3.5-flash-lite tra 400 neu set thinkingConfig)
        if ($model -notmatch 'flash-lite') {
            $tb = if ($thinking -ge 0) { $thinking } else { $AssistantThinking }
            if ($tb -ge 0) { $genCfg.thinkingConfig = @{ thinkingBudget = $tb } }
        }
        $bodyObj = @{
            systemInstruction = @{ parts = @(@{ text = $sysText }) }
            contents = @(@{ role = "user"; parts = @(@{ text = $userText }) })
            generationConfig = $genCfg
        }
        $bodyJson = ($bodyObj | ConvertTo-Json -Depth 6 -Compress)
        $r = Invoke-GeminiJsonPost $model $bodyJson $timeoutMs $maxTries
        if ($r -and $r.candidates -and $r.candidates.Count -gt 0 -and $r.candidates[0].content -and $r.candidates[0].content.parts) {
            $ansParts = @($r.candidates[0].content.parts | Where-Object { (-not $_.thought) -and $_.text })
            if ($ansParts.Count -gt 0) { return [string]$ansParts[-1].text }
            if ($r.candidates[0].content.parts.Count -gt 0) { return [string]$r.candidates[0].content.parts[-1].text }
        }
        return $null
    }
    $useBase = if ($useProv -eq "tokenharbor") { $ThBaseUrl } else { $ActiveBase }
    $useKey  = if ($useProv -eq "tokenharbor") { $KeyThk } else { $ActiveKey }
    $bodyObj = @{
        model = $model
        messages = @(
            @{ role = "system"; content = $sysText }
            @{ role = "user"; content = $userText }
        )
        temperature = $temp
        max_tokens = $maxTokens
        response_format = @{ type = "json_object" }
    }
    $bodyJson = ($bodyObj | ConvertTo-Json -Depth 6 -Compress)
    $r = Invoke-OpenAiChat $useBase $useKey $bodyJson $timeoutMs $model $maxTries
    if ($r -and $r.choices -and $r.choices.Count -gt 0 -and $r.choices[0].message) {
        return [string]$r.choices[0].message.content
    }
    return $null
}

function Get-LlmKey {
    if ($ApiKey) { return $ApiKey }
    if ($KeyThk) { return $KeyThk }
    return $ActiveKey
}

function Test-IsToxic([string]$speaker, [string]$text, [string]$recentChat) {
    if (-not (Get-LlmKey)) { return @{ toxic = $false; reason = "" } }
    $guardUser = "Bối cảnh chat gần nhất:`n$recentChat`n---`nNgười nói: $speaker`nTin nhắn cần phân tích: $text"
    $gTry = @($GuardModel)
    if ($ApiKey -and $GuardModel -ne "gemini:gemini-3.1-flash-lite") { $gTry += "gemini:gemini-3.1-flash-lite" }
    if ($KeyThk -and $GuardModel -ne "tokenharbor:deepseek-v4.1-flash:free") { $gTry += "tokenharbor:deepseek-v4.1-flash:free" }
    foreach ($gm in $gTry) {
        try {
            $raw = Invoke-LlmRawText $gm $GuardPrompt $guardUser 140 0.1 4000 -1 1
            if (-not $raw) { continue }
            $cleanRaw = ([string]$raw) -replace '(?s)<think>.*?</think>', ''
            $cleanRaw = $cleanRaw.Trim() -replace '^```[a-zA-Z]*\s*', '' -replace '\s*```$', ''
            if ($cleanRaw -match '(?s)(\{.*\})') { $cleanRaw = $Matches[1] }
            $p = $cleanRaw.Trim() | ConvertFrom-Json
            return @{ toxic = [bool]$p.toxic; reason = [string]$p.reason }
        } catch {}
    }
    return @{ toxic = $false; reason = "" }
}

$script:QuipPrompt = @'
Em là trợ lý AI dễ thương, lanh lợi của __OWNER_NAME__ trong Mini World.
__OWNER_NAME__ vừa ra 1 lệnh và lệnh ĐÃ CHẠY XONG tức thì. Hãy viết ĐÚNG 1 câu phản hồi tiếng Việt CÓ DẤU ngắn gọn (<= 110 ký tự), LUÔN gọi "__OWNER_NAME__" và xưng "em", tự nhiên ("nha~", "ạ~"), bám đúng tên mục tiêu/ngữ cảnh chat.
QUY TẮC BẮT BUỘC:
- CẤM mở đầu bằng "Đã ...".
- CẤM gọi là "Onii-chan", "chủ nhân" hay dùng câu sáo rỗng ("theo lệnh", "đẳng cấp", "khí chất", "thế trận", "sẵn sàng phục vụ").
- Không lặp ý hay cấu trúc câu đã dùng ở lịch sử. Không markdown, không emoji.
Trả về JSON duy nhất: {"reply":"..."}
'@

# === BO NHO TU HOC CACH NHAN TIN PHONG CHAT (PERSISTENT ONLINE LEARNER: mw_ai_brain.json) ===
$script:BrainPath = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_ai_brain.json" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_ai_brain.json" }
$script:BrainDirty = $false
$script:BrainLastSave = [DateTime]::UtcNow
$script:Brain = @{
    enabled = $true
    players = @{}
    slang   = @{}
    phrases = New-Object System.Collections.Generic.List[string]
    rules   = New-Object System.Collections.Generic.List[hashtable]
    owner_quotes = New-Object System.Collections.Generic.List[string]
}
$script:KnownSlangRx = '(?i)(?:^|\s)(ckh|dr|chs|trl|kỉu|kiu|lỏ|dí|gắt|gat|đỉnh|dinh|xịn|khét|khet|nhma|hong|hông|tui|lụy|luy|mượt|muot|phèn|phen|ngầu|ngau|keo|chất|căng|cang|xỉu|xiu|rén|ren|cay|nhây|nhay|flex|overhop|slay|chill|vibing|toxic|lag|vkl|ntn|sao v|kì v|ủa)(?=$|\s|[.,!?])'

function Load-AiBrain {
    if (-not (Test-Path $script:BrainPath)) { return }
    try {
        $raw = Get-Content -Path $script:BrainPath -Raw -Encoding UTF8
        if (-not $raw) { return }
        $j = $raw | ConvertFrom-Json
        if ($null -ne $j.enabled) { $script:Brain.enabled = [bool]$j.enabled }
        $script:Brain.players = @{}
        if ($j.players) {
            foreach ($prop in $j.players.PSObject.Properties) {
                $pv = $prop.Value
                $qs = New-Object System.Collections.Generic.List[string]
                if ($pv.quotes) { foreach ($q1 in $pv.quotes) { if ($q1) { $qs.Add([string]$q1) } } }
                $script:Brain.players[[string]$prop.Name] = @{
                    nick   = [string]$pv.nick
                    msgs   = [int]$pv.msgs
                    quotes = $qs
                    seen   = [string]$pv.seen
                }
            }
        }
        $script:Brain.slang = @{}
        if ($j.slang) {
            foreach ($sp in $j.slang.PSObject.Properties) {
                $script:Brain.slang[[string]$sp.Name] = [int]$sp.Value
            }
        }
        $script:Brain.phrases.Clear()
        if ($j.phrases) { foreach ($ph in $j.phrases) { if ($ph) { $script:Brain.phrases.Add([string]$ph) } } }
        $script:Brain.rules.Clear()
        if ($j.rules) {
            foreach ($rl in $j.rules) {
                if ($rl -and $rl.key -and $rl.val) {
                    $script:Brain.rules.Add(@{ key = [string]$rl.key; val = [string]$rl.val })
                }
            }
        }
        $script:Brain.owner_quotes.Clear()
        if ($j.owner_quotes) { foreach ($oq in $j.owner_quotes) { if ($oq) { $script:Brain.owner_quotes.Add([string]$oq) } } }
    } catch {}
}

function Save-AiBrain([bool]$force = $false) {
    if (-not $script:BrainDirty -and (-not $force)) { return }
    if ((-not $force) -and ([DateTime]::UtcNow - $script:BrainLastSave).TotalSeconds -lt 15.0) { return }
    try {
        $pOut = @{}
        foreach ($kv in $script:Brain.players.GetEnumerator()) {
            $pOut[$kv.Key] = @{
                nick   = $kv.Value.nick
                msgs   = $kv.Value.msgs
                quotes = @($kv.Value.quotes)
                seen   = $kv.Value.seen
            }
        }
        $obj = @{
            enabled      = $script:Brain.enabled
            players      = $pOut
            slang        = $script:Brain.slang
            phrases      = @($script:Brain.phrases)
            rules        = @($script:Brain.rules)
            owner_quotes = @($script:Brain.owner_quotes)
        }
        $json = ($obj | ConvertTo-Json -Depth 6)
        $tmp = $script:BrainPath + ".tmp"
        [IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -Path $tmp -Destination $script:BrainPath -Force
        $script:BrainDirty = $false
        $script:BrainLastSave = [DateTime]::UtcNow
    } catch {}
}

function Learn-FromRoomChat([string]$uid, [string]$nick, [string]$text, [bool]$isOwnerMsg = $false) {
    if (-not $script:Brain.enabled) { return }
    if (-not $uid -or -not $text) { return }
    $clean = (($text -replace '#c[0-9a-fA-F]{6}|#[A-Za-z]\d*', '' -replace '[\r\n]+', ' ') -replace '\s+', ' ').Trim()
    if ($clean.Length -lt 2 -or $clean.Length -gt 95) { return }
    if ($clean -match '^/ai\b|^https?://|^\d{5,}$') { return }
    # Tuyet doi khong hoc cau chui tuc/xuc pham de tranh lam ban phong cach AI
    $normCheck = Get-GuardNormalizedText $clean
    if (Test-GuardInstantToxic $clean $normCheck) { return }

    # 1. Hoc tan suat tieng long / viet tat thuc te trong phong
    $ms = [regex]::Matches($clean, $script:KnownSlangRx)
    foreach ($m in $ms) {
        $tok = $m.Groups[1].Value.ToLower().Trim()
        if ($tok.Length -ge 1) {
            if ($script:Brain.slang.ContainsKey($tok)) { $script:Brain.slang[$tok] = [int]$script:Brain.slang[$tok] + 1 }
            else { $script:Brain.slang[$tok] = 1 }
        }
    }
    if ($script:Brain.slang.Count -gt 120) {
        $dropKeys = @($script:Brain.slang.GetEnumerator() | Sort-Object Value | Select-Object -First 30 | ForEach-Object { $_.Key })
        foreach ($dk in $dropKeys) { $script:Brain.slang.Remove($dk) }
    }

    # 2. Luu ho so phong cach tung nguoi choi (ton tai vinh vien qua restart)
    if (-not $script:Brain.players.ContainsKey($uid)) {
        if ($script:Brain.players.Count -ge 200) {
            $oldUid = ($script:Brain.players.GetEnumerator() | Sort-Object { $_.Value.seen } | Select-Object -First 1).Key
            if ($oldUid) { $script:Brain.players.Remove($oldUid) }
        }
        $script:Brain.players[$uid] = @{
            nick   = $nick
            msgs   = 0
            quotes = New-Object System.Collections.Generic.List[string]
            seen   = (Get-Date -Format 'yyyy-MM-dd HH:mm')
        }
    }
    $pl = $script:Brain.players[$uid]
    if ($nick) { $pl.nick = $nick }
    $pl.msgs = [int]$pl.msgs + 1
    $pl.seen = (Get-Date -Format 'yyyy-MM-dd HH:mm')
    if ($clean.Length -ge 6 -and (-not $pl.quotes.Contains($clean))) {
        $pl.quotes.Add($clean)
        while ($pl.quotes.Count -gt 5) { $pl.quotes.RemoveAt(0) }
    }

    # 3. Luu cau mau chat tu nhien cua phong & giong chu phong
    if ($isOwnerMsg) {
        if ($clean.Length -ge 5 -and (-not $script:Brain.owner_quotes.Contains($clean))) {
            $script:Brain.owner_quotes.Add($clean)
            while ($script:Brain.owner_quotes.Count -gt 15) { $script:Brain.owner_quotes.RemoveAt(0) }
        }
    } elseif ($clean.Length -ge 8 -and $clean.Length -le 65) {
        if (-not $script:Brain.phrases.Contains($clean)) {
            $script:Brain.phrases.Add($clean)
            while ($script:Brain.phrases.Count -gt 80) { $script:Brain.phrases.RemoveAt(0) }
        }
    }
    $script:BrainDirty = $true
}

function Add-BrainRule([string]$key, [string]$val) {
    $k = $key.Trim(); $v = $val.Trim()
    if (-not $k -or -not $v) { return $false }
    for ($i = $script:Brain.rules.Count - 1; $i -ge 0; $i--) {
        if ($script:Brain.rules[$i].key -ieq $k) { $script:Brain.rules.RemoveAt($i) }
    }
    $script:Brain.rules.Add(@{ key = $k; val = $v })
    while ($script:Brain.rules.Count -gt 80) { $script:Brain.rules.RemoveAt(0) }
    $script:BrainDirty = $true
    Save-AiBrain $true
    return $true
}

function Remove-BrainRule([string]$needle) {
    $n = (Remove-Diacritics $needle.ToLower()).Trim()
    if (-not $n) { return 0 }
    $rm = 0
    for ($i = $script:Brain.rules.Count - 1; $i -ge 0; $i--) {
        $rk = Remove-Diacritics ($script:Brain.rules[$i].key.ToLower())
        $rv = Remove-Diacritics ($script:Brain.rules[$i].val.ToLower())
        if ($rk.Contains($n) -or $rv.Contains($n)) {
            $script:Brain.rules.RemoveAt($i)
            $rm++
        }
    }
    if ($rm -gt 0) { $script:BrainDirty = $true; Save-AiBrain $true }
    return $rm
}

function Get-BrainContextSnippet([string]$callerUin, [string]$rosterText, [string]$question) {
    $parts = New-Object System.Collections.Generic.List[string]
    # 1. Quy tac / kien thuc chu phong da day (uu tien khop tu khoa trong cau hoi)
    if ($script:Brain.rules.Count -gt 0) {
        $qN = Remove-Diacritics $question.ToLower()
        $matched = New-Object System.Collections.Generic.List[string]
        $other = New-Object System.Collections.Generic.List[string]
        foreach ($r in $script:Brain.rules) {
            $kN = Remove-Diacritics $r.key.ToLower()
            $line = "$($r.key)=$($r.val)"
            if ($kN.Length -ge 2 -and $qN.Contains($kN)) { $matched.Add($line) }
            else { $other.Add($line) }
        }
        $pick = @($matched)
        if ($pick.Count -lt 4) { $pick += @($other | Select-Object -Last (4 - $pick.Count)) }
        if ($pick.Count -gt 0) { $parts.Add("Chủ phòng đã dạy: " + ($pick -join " ; ")) }
    }
    # 2. Tieng long / cach nhan tin phong nay hay dung
    if ($script:Brain.slang.Count -gt 0) {
        $topSlang = @($script:Brain.slang.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 8 | ForEach-Object { $_.Key })
        if ($topSlang.Count -gt 0) { $parts.Add("Từ lóng phòng hay dùng: " + ($topSlang -join ", ")) }
    }
    # 3. Tri nho lau dai ve nguoi dang hoi (hoac nguoi trong phong)
    if ($callerUin -and $script:Brain.players.ContainsKey($callerUin)) {
        $cp = $script:Brain.players[$callerUin]
        if ($cp.quotes.Count -gt 0) {
            $qs = @($cp.quotes | Select-Object -Last 2) -join " | "
            $parts.Add("Kiểu chat quen của $($cp.nick): $qs")
        }
    } elseif ($script:Brain.phrases.Count -gt 0) {
        $ph = @($script:Brain.phrases | Select-Object -Last 2) -join " | "
        $parts.Add("Mẫu chat phòng: $ph")
    }
    $out = ($parts -join " || ")
    if ($out.Length -gt 380) { $out = $out.Substring(0, 377) + "..." }
    return $out
}

function Get-BrainStatsLine {
    $st = if ($script:Brain.enabled) { "Đang bật" } else { "Đang tắt" }
    return "Bộ nhớ tự học: $st | $($script:Brain.players.Count) người chơi | $($script:Brain.phrases.Count) mẫu chat | $($script:Brain.slang.Count) từ lóng | $($script:Brain.rules.Count) kiến thức đã dạy."
}

Load-AiBrain
function Invoke-DynamicActionQuip([string]$userCmd, [string]$actionName, [string]$targetLabel, [string]$execResult, [string]$recentChatText, [string]$historyText, [string]$fallbackReply) {
    if (-not (Get-LlmKey)) { return $fallbackReply }
    $gemCool = ($script:ModelCooldownUntil -and $script:ModelCooldownUntil.ContainsKey("gemini:gemini-3.5-flash-lite") -and (Get-Date) -lt $script:ModelCooldownUntil["gemini:gemini-3.5-flash-lite"])
    $qModel = if ($ApiKey -and (-not $gemCool)) { "gemini:gemini-3.5-flash-lite" } elseif ($KeyThk) { "tokenharbor:deepseek-v4.1-flash:free" } else { "gemini:gemini-3.5-flash-lite" }
    $styles = @(
        "Kiểu cà khịa nhẹ, vui vẻ",
        "Kiểu gọn lỏn, chất, ít chữ",
        "Kiểu đồng đội ăn ý, tự nhiên",
        "Kiểu bình luận viên trận đấu dí dỏm",
        "Kiểu châm biếm nhẹ mục tiêu",
        "Kiểu kể chuyện nửa đùa nửa thật, đời thường",
        "Kiểu cực ngắn kiểu GenZ Việt Nam tự nhiên"
    )
    $stPick = if ($script:AiMood -and $script:AiMood -ne "tu_do") { "Phong cách chủ phòng đang chọn: $($script:AiMood)" } else { $styles[(Get-Random -Maximum $styles.Count)] }
    $uTxt = "Lệnh vừa chạy xong: '$userCmd' (action=$actionName, mục tiêu=$targetLabel, kết quả=$execResult)`nPhong cách lượt này: $stPick`nChat phòng gần nhất:`n$recentChatText`nCác câu đã nói gần đây (CẤM lặp khung):`n$historyText`n(BẮT BUỘC viết tiếng Việt CÓ ĐẦY ĐỦ DẤU thanh điệu, cấm không dấu)"
    try {
        $qSysPrompt = $script:QuipPrompt.Replace("__OWNER_NAME__", (Get-OwnerDisplayName))
        $raw = Invoke-LlmRawText $qModel $qSysPrompt $uTxt 100 0.92 1400 0 1
        if ($raw) {
            $c = ([string]$raw) -replace '(?s)<think>.*?</think>', ''
            $c = $c.Trim() -replace '^```[a-zA-Z]*\s*', '' -replace '\s*```$', ''
            if ($c -match '(?s)(\{.*\})') { $c = $Matches[1] }
            $p = $c | ConvertFrom-Json
            if ($p -and $p.reply) {
                $r = ([string]$p.reply).Replace('$', '').Replace('**', '').Replace('`', '').Trim()
                if ($r.Length -ge 4 -and (-not (Test-IsUnaccentedVnReply $r))) { return $r }
            }
        }
    } catch {}
    return $fallbackReply
}
function Ask-GeminiAssistant([string]$callerUin, [string]$callerName, [string]$rosterText, [string]$recentPlayersText, [string]$recentChatText, [string]$historyText, [string]$question, [string]$roomStateText = "", [string]$playerMemText = "") {
    if (-not (Get-LlmKey)) { return @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; actions = @(); reply = "Chưa cấu hình API key." } }
    $isOwnerCaller = (Test-IsOwnerUin $callerUin)
    $ownerCallName = if ($isOwnerCaller) { Get-OwnerDisplayName $callerName } else { Get-OwnerDisplayName }
    $callerRoleLlm = Get-UserRole $callerUin
    $sysPromptToUse = if ($isOwnerCaller) { $OwnerSystemPrompt.Replace("__OWNER_NAME__", $ownerCallName) } else { $GuestSystemPrompt }
    if ((-not $isOwnerCaller) -and $callerRoleLlm -in @("vip","mod","admin")) {
        $allowCsv = ((Get-AllowedActionsForRole $callerRoleLlm) -join ", ")
        $sysPromptToUse = $GuestSystemPrompt + "`n=== QUYỀN ĐẶC BIỆT ĐƯỢC CHỦ PHÒNG CẤP (ROLE $($script:RoleLabels[$callerRoleLlm])) ===`nNgười này ĐÃ ĐƯỢC CHỦ PHÒNG CẤP ROLE $($script:RoleLabels[$callerRoleLlm])! Họ ĐƯỢC PHÉP dùng các action sau: [$allowCsv]. Khi họ yêu cầu lệnh hợp lệ nằm trong danh sách này (và KHÔNG nhắm phạt chủ phòng $ownerCallName), HÃY trả về đúng action/target/arg tương ứng thay vì từ chối; nếu lệnh ngoài danh sách mới từ chối gọn."
    }
    $tempToUse = if ($isOwnerCaller) { 0.68 } else { 0.82 }
    $ownerVibes = @(
        "Dễ thương, ngoan ngoãn, tự nhiên: LUÔN gọi $ownerCallName và xưng em, pha nhẹ 'nha~', 'ạ~'; tuyệt đối không cà khịa ngược $ownerCallName; CẤM gọi 'Onii-chan', CẤM mở đầu bằng 'Đã ...'.",
        "Lanh lợi, dí dỏm, luôn đứng về phía $ownerCallName và bám đúng tình huống phòng; đổi cấu trúc câu so với các lượt trước, gọi $ownerCallName xưng em.",
        "Dịu dàng, nhiệt tình nghe lời $ownerCallName 100%, nói gọn tự nhiên ('nha~', 'ạ~'); CẤM gọi 'Onii-chan', 'chủ nhân' hay nói kiểu robot sáo rỗng.",
        "Vui tươi cổ vũ ${ownerCallName}: hỏi đùa về bản thân thì khen ngọt ngào, hỏi kiến thức thì đáp gọn chuẩn xác rồi gọi $ownerCallName xưng em."
    )
    $guestVibes = @(
        "Tỉnh táo phân biệt khen/chê: khách khen AI hoặc $ownerCallName thì đáp kiêu ngạo nhẹ ('Chuyện đương nhiên', 'Biết điều đấy'); khách chê/cà khịa/chửi lóng ('tuất','lỏ','gà','minh ngu') thì phản đòn sắc bén bám đúng ngữ cảnh.",
        "Lạnh lùng, thông minh, ít lời nhưng thấm: hỏi kiến thức/game thì đáp chuẩn xác đi thẳng vào trọng tâm; bị troll thì bẻ gãy bằng lập luận sắc, cấm dùng 'soi gương' hay 'bạn xấu'.",
        "Đọc kỹ các dòng chat [KHÁCH] và trí nhớ người chơi để bắt thóp, đối đáp có chiều sâu; cấm khen khách, cấm dùng từ ngọt 'nha/nhé/ạ/dạ', cấm lặp câu cũ."
    )
    $pickedVibe = if ($isOwnerCaller) {
        $ownerVibes[(Get-Random -Maximum $ownerVibes.Count)]
    } else {
        $guestVibes[(Get-Random -Maximum $guestVibes.Count)]
    }
    $moodHint = if ($isOwnerCaller -and $script:AiMood -and $script:AiMood -ne "tu_do") { " | Chế độ giọng chủ phòng đang bật: $($script:AiMood)." } else { "" }
    $roleDirective = if ($isOwnerCaller) {
        "=== XÁC NHẬN DANH TÍNH: NGƯỜI ĐANG GỌI LÀ CHỦ PHÒNG TÊN $ownerCallName (UID=$callerUin) — KHÔNG PHẢI KHÁCH ===`nXưng hô bắt buộc: gọi tên trong game là $ownerCallName, xưng em (cấm gọi Onii-chan hay chủ nhân).`nPhong cách lượt này với ${ownerCallName}: $pickedVibe$moodHint"
    } else {
        "=== XÁC NHẬN DANH TÍNH: NGƯỜI ĐANG GỌI LÀ KHÁCH ($callerName, UID=$callerUin) — KHÔNG PHẢI CHỦ NHÂN ===`nPhong cách lượt này với KHÁCH: $pickedVibe"
    }
    $histLines = @($historyText -split "`n")
    if ($histLines.Count -gt 6) { $historyText = ($histLines | Select-Object -Last 6) -join "`n" }
    $taggedRoster = Format-TaggedRoster $rosterText
    $taggedChat = Format-TaggedChat $recentChatText
    $brainCtx = Get-BrainContextSnippet $callerUin $rosterText $question
    $brainLine = if ($brainCtx) { "`nKinh nghiệm tự học từ phòng chat: $brainCtx" } else { "" }
    $callerTagEnd = if ($isOwnerCaller) { "CHỦ NHÂN ($ownerCallName, UID=$callerUin)" } else { "KHÁCH ($callerName, UID=$callerUin)" }
    $ownerEndRule = if ($isOwnerCaller) { "Đây là chủ phòng $ownerCallName — BẮT BUỘC gọi $ownerCallName và xưng em tự nhiên dễ thương, cấm gọi Onii-chan hoặc chủ nhân, tuyệt đối không cà khịa ngược" } else { "Đây là KHÁCH — tuyệt đối không nhận nhầm là chủ nhân hay $ownerCallName, không thực thi lệnh quản trị" }
    $userText = "$roleDirective`nTrạng thái phòng: $roomStateText`nTrong phòng (đã gắn nhãn vai trò): $taggedRoster`nVừa rời phòng: $recentPlayersText`nTrí nhớ riêng về $callerTagEnd`: $playerMemText$brainLine`n8 dòng chat gần nhất (đã gắn nhãn [CHỦ NHÂN]/[KHÁCH]):`n$taggedChat`nLịch sử gần nhất (CẤM lặp câu chữ đã dùng):`n$historyText`n>>> Yêu cầu hiện tại từ $callerTagEnd`: $question <<<`n(BẮT BUỘC trả lời bằng tiếng Việt CÓ ĐẦY ĐỦ DẤU thanh điệu; $ownerEndRule)"
    $qNormAsk = Remove-Diacritics $question.ToLower()
    $ownerWantsRoastOther = ($isOwnerCaller -and ($qNormAsk -match '\b(chui|ca\s*khia|khia|mang|troll|da\s*xoay|dim)\b'))
    $ownerRoastLeakRx = '(?i)(tự\s*luyến|ảo\s*tưởng|bớt\s*ảo|nhìn\s*gương|soi\s*gương|câu\s*trả\s*lời\s*là\s*không|đừng\s*phiền\s*tôi|chỉ\s*chủ\s*phòng\s*mới|không\s*phải\s*chủ)' 
    if (-not $script:ModelCooldownUntil) { $script:ModelCooldownUntil = @{} }
    $modelsToTry = $ActiveChain

    # --- Duong dua song song C# (Gemini 3.5 Lite 0ms || Gemini 3.1 Lite 350ms || DeepSeek 700ms, co retry keep-alive) ---
    $raceCandidates = New-Object System.Collections.Generic.List[string]
    foreach ($mc in @("gemini:gemini-3.5-flash-lite", "gemini:gemini-3.1-flash-lite", "tokenharbor:deepseek-v4.1-flash:free", "gemini:gemini-flash-lite-latest")) {
        if ($modelsToTry -contains $mc) {
            $onCool = ($script:ModelCooldownUntil.ContainsKey($mc) -and (Get-Date) -lt $script:ModelCooldownUntil[$mc])
            if (-not $onCool) { $raceCandidates.Add($mc) }
        }
        if ($raceCandidates.Count -ge 3) { break }
    }
    if ($raceCandidates.Count -ge 2) {
        $rSpecs = @(); $rUrls = @(); $rHdrN = @(); $rHdrV = @(); $rBodies = @()
        foreach ($rcSpec in $raceCandidates) {
            if ($rcSpec -match '^gemini:(.+)$') {
                $gm = $Matches[1]
                $gGen = @{ temperature = $tempToUse; maxOutputTokens = 260; responseMimeType = "application/json" }
                if ($gm -notmatch 'flash-lite') {
                    $gGen.thinkingConfig = @{ thinkingBudget = 0 }
                }
                $gObj = @{
                    systemInstruction = @{ parts = @(@{ text = $sysPromptToUse }) }
                    contents = @(@{ role = "user"; parts = @(@{ text = $userText }) })
                    generationConfig = $gGen
                }
                $rSpecs  += $rcSpec
                $rUrls   += "https://generativelanguage.googleapis.com/v1beta/models/${gm}:generateContent"
                $rHdrN   += "x-goog-api-key"
                $rHdrV   += $ApiKey
                $rBodies += ($gObj | ConvertTo-Json -Depth 6 -Compress)
            } elseif ($rcSpec -match '^tokenharbor:(.+)$') {
                $dm = $Matches[1]
                $dObj = @{
                    model = $dm
                    messages = @(@{ role = "system"; content = $sysPromptToUse }, @{ role = "user"; content = $userText })
                    temperature = $tempToUse; max_tokens = 400; response_format = @{ type = "json_object" }
                }
                $rSpecs  += $rcSpec
                $rUrls   += ($ThBaseUrl.TrimEnd('/')) + "/chat/completions"
                $rHdrN   += "Authorization"
                $rHdrV   += "Bearer $KeyThk"
                $rBodies += ($dObj | ConvertTo-Json -Depth 6 -Compress)
            }
        }
        try {
            # Stagger 350ms + timeout 6000ms: nhanh 1.2-1.5s khi on dinh, khong cat ngang khi mang cham 3-5s
            $rr = [MwFastLlm]::RaceParallel($rSpecs, $rUrls, $rHdrN, $rHdrV, $rBodies, 350, 6000)
            foreach ($re in $rr.Errors) {
                if ($re) {
                    Write-BridgeLog "[API-ERR-RACE] $re"
                    if ($re -match '^([^ ]+) -> .*(HTTP 429|quota)') {
                        $script:ModelCooldownUntil[$Matches[1]] = (Get-Date).AddSeconds(600)
                    } elseif ($re -match '^([^ ]+) -> .*(HTTP 503|timed out)') {
                        $script:ModelCooldownUntil[$Matches[1]] = (Get-Date).AddSeconds(90)
                    }
                }
            }
            if ($rr -and $rr.RawBody) {
                $rawText = $null
                $jResp = $rr.RawBody | ConvertFrom-Json
                if ($rr.WinnerSpec -like 'gemini:*') {
                    if ($jResp.candidates -and $jResp.candidates.Count -gt 0 -and $jResp.candidates[0].content.parts) {
                        $ap = @($jResp.candidates[0].content.parts | Where-Object { (-not $_.thought) -and $_.text })
                        if ($ap.Count -gt 0) { $rawText = [string]$ap[-1].text }
                    }
                } else {
                    if ($jResp.choices -and $jResp.choices.Count -gt 0 -and $jResp.choices[0].message) {
                        $rawText = [string]$jResp.choices[0].message.content
                    }
                }
                if ($rawText) {
                    $rawText = ([string]$rawText) -replace '(?s)<think>.*?</think>', ''
                    $rawText = $rawText.Trim()
                    if ($rawText.StartsWith('```')) { $rawText = ($rawText -replace '^```[a-zA-Z]*\s*', '' -replace '\s*```$', '').Trim() }
                    if ($rawText -match '(?s)(\{.*\})') { $rawText = $Matches[1] }
                    $parsed = $rawText | ConvertFrom-Json
                    $actList = @()
                    if ($parsed.actions -and $parsed.actions.Count -gt 0) {
                        foreach ($aItem in $parsed.actions) {
                            if ($aItem -and $aItem.action) {
                                $actList += @{
                                    action = ([string]$aItem.action).ToLower()
                                    target = if ($null -ne $aItem.target) { [string]$aItem.target } else { "0" }
                                    arg    = if ($null -ne $aItem.arg) { [string]$aItem.arg } else { "" }
                                    arg2   = if ($null -ne $aItem.arg2) { [string]$aItem.arg2 } else { "" }
                                }
                            }
                            if ($actList.Count -ge 4) { break }
                        }
                    }
                    $mainAct = if ($parsed.action) { ([string]$parsed.action).ToLower() } elseif ($actList.Count -gt 0) { $actList[0].action } else { "chat" }
                    $rReply = ([string]$parsed.reply).Replace('$', '').Replace('**', '').Replace('`', '').Trim()
                    $leakedOwnerRoast = ($isOwnerCaller -and $mainAct -eq "chat" -and (-not $ownerWantsRoastOther) -and ($rReply -match $ownerRoastLeakRx))
                    if ($leakedOwnerRoast) {
                        Write-BridgeLog "[LLM-OWNER-GUARD] Loai cau tra loi nham giong khach voi chu nhan tu $($rr.WinnerSpec): $rReply"
                    }
                    if ($rReply -and (-not $leakedOwnerRoast) -and (-not (Test-IsUnaccentedVnReply $rReply))) {
                        Write-BridgeLog "[LLM-RACE] $($rr.WinnerSpec) won in $($rr.ElapsedMs)ms -> act=$mainAct"
                        return @{
                            action = $mainAct
                            target = if ($null -ne $parsed.target) { [string]$parsed.target } else { "0" }
                            arg    = if ($null -ne $parsed.arg) { [string]$parsed.arg } else { "" }
                            arg2   = if ($null -ne $parsed.arg2) { [string]$parsed.arg2 } else { "" }
                            actions = $actList
                            model  = $rr.WinnerSpec
                            reply  = $rReply
                        }
                    }
                }
            }
        } catch {}
    }

    $deadline = (Get-Date).AddSeconds(14)
    for ($attempt = 0; $attempt -lt $modelsToTry.Count; $attempt++) {
        $curModel = $modelsToTry[$attempt]
        if ($attempt -lt ($modelsToTry.Count - 1) -and $script:ModelCooldownUntil.ContainsKey($curModel) -and (Get-Date) -lt $script:ModelCooldownUntil[$curModel]) {
            continue
        }
        $left = [int][Math]::Max(2500, ($deadline - (Get-Date)).TotalMilliseconds)
        if ((Get-Date) -ge $deadline) { break }
        $perTryMs = if ($curModel -match 'flash-lite') { [Math]::Min($left, 5500) } else { [Math]::Min($left, 6500) }
        $fbTokens = if ($curModel -like 'tokenharbor:*') { 400 } else { 260 }
        try {
            $fallbackThink = if ($isOwnerCaller -and $curModel -match 'gemini-3-flash') { 256 } else { -1 }
            $raw = Invoke-LlmRawText $curModel $sysPromptToUse $userText $fbTokens $tempToUse $perTryMs $fallbackThink 1
            if (-not $raw) {
                Write-BridgeLog "[API-EMPTY] $curModel tra ve noi dung rong"
                if ($attempt -lt ($modelsToTry.Count - 1)) { continue }
                return @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; actions = @(); reply = "Không nhận được phản hồi từ AI, thử lại sau vài giây." }
            }
            $raw = ([string]$raw) -replace '(?s)<think>.*?</think>', ''
            $raw = $raw.Trim()
            if ($raw.StartsWith('```')) {
                $raw = ($raw -replace '^```[a-zA-Z]*\s*', '' -replace '\s*```$', '').Trim()
            }
            if ($raw -match '(?s)(\{.*\})') { $raw = $Matches[1] }
            $parsed = $raw | ConvertFrom-Json
            $actList = @()
            if ($parsed.actions -and $parsed.actions.Count -gt 0) {
                foreach ($aItem in $parsed.actions) {
                    if ($aItem -and $aItem.action) {
                        $actList += @{
                            action = ([string]$aItem.action).ToLower()
                            target = if ($null -ne $aItem.target) { [string]$aItem.target } else { "0" }
                            arg    = if ($null -ne $aItem.arg) { [string]$aItem.arg } else { "" }
                            arg2   = if ($null -ne $aItem.arg2) { [string]$aItem.arg2 } else { "" }
                        }
                    }
                    if ($actList.Count -ge 4) { break }
                }
            }
            $mainAct = if ($parsed.action) { ([string]$parsed.action).ToLower() } elseif ($actList.Count -gt 0) { $actList[0].action } else { "chat" }
            $answer = @{
                action  = $mainAct
                target  = if ($null -ne $parsed.target) { [string]$parsed.target } else { "0" }
                arg     = if ($null -ne $parsed.arg) { [string]$parsed.arg } else { "" }
                arg2    = if ($null -ne $parsed.arg2) { [string]$parsed.arg2 } else { "" }
                actions = $actList
                model   = $curModel
                reply   = ([string]$parsed.reply).Replace('$', '').Replace('**', '').Replace('`', '').Trim()
            }
            if ((Test-IsUnaccentedVnReply $answer.reply) -and $attempt -lt ($modelsToTry.Count - 1)) {
                Write-BridgeLog "[LLM-NOACCENT] $curModel tra loi khong dau -> failover model ke tiep"
                continue
            }
            return $answer
        } catch {
            $eMsg = [string]$_.Exception.Message
            Write-BridgeLog "[API-ERR] $curModel -> $eMsg"
            if ($eMsg -match '\(429\)|Too Many Requests|quota') {
                $script:ModelCooldownUntil[$curModel] = (Get-Date).AddSeconds(600)
                Write-BridgeLog "[API-COOLDOWN] $curModel tam nghi 600s (429)"
            } elseif ($eMsg -match '\(503\)|Server Unavailable|timed out') {
                $script:ModelCooldownUntil[$curModel] = (Get-Date).AddSeconds(90)
                Write-BridgeLog "[API-COOLDOWN] $curModel tam nghi 90s (503/timeout)"
            }
            if ($attempt -lt ($modelsToTry.Count - 1)) { continue }
            return @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; actions = @(); reply = "AI đang bận, thử lại sau vài giây." }
        }
    }
    return @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; actions = @(); reply = "AI đang bận, thử lại sau vài giây." }
}

function Test-ParentGoneAndShutdown {
    if ($WatchParentPid -le 0) { return }
    $alive = $false
    try {
        $wp = [System.Diagnostics.Process]::GetProcessById($WatchParentPid)
        if ($wp -and -not $wp.HasExited) {
            if ($null -eq $script:WatchParentStart -or $wp.StartTime -eq $script:WatchParentStart) {
                $alive = $true
            }
        }
    } catch {}
    if ($alive) { return }
    try { Write-BridgeLog "[EXIT] run_bot.bat (PID $WatchParentPid) da dong -> tu dong tat mw_voice, mw_dnsfix, mw_bot, mw_cloud_keeper va AI bridge." } catch {}
    try { Save-AiBrain $true } catch {}
        try { Save-SocialDb $true } catch {}
    try { [MwMusicPlayer]::Stop() } catch {}
    try { $null = [MwAiVoiceHub]::StopAll() } catch {}
    try { $null = Stop-AiBotmic } catch {}
    try { $null = Stop-AiBotchat } catch {}
    try { [MwHeadlessAiFollower]::Stop() } catch {}
    try { [MwHeadlessAntiMicGuard]::Stop() } catch {}
    try { Release-PcAiLease } catch {}
    try { $null = [MwAiChatHub]::StopAll() } catch {}
    try { Set-AutoNoimicWhitelist "" } catch {}
    foreach ($pn in @("mw_voice", "mw_dnsfix", "mw_bot", "mw_cloud_keeper")) {
        try { Stop-Process -Name $pn -Force -ErrorAction SilentlyContinue } catch {}
    }
    try {
        Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
            $_.Name -like "python*.exe" -and $_.CommandLine -like "*mw_voice_bridge.py*"
        } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    } catch {}
    try { Close-IpcSocket } catch {}
    exit 0
}

Write-BridgeLog "[*] Starting /AI Virtual Assistant v7 on ${IpcHost}:${IpcPort} (provider=$Provider guard=$GuardModel assistant=$($ActiveChain -join ',') owner=$OwnerUin watchParent=$WatchParentPid)..."
$GuardSuspectRx = '(?i)(?:(?<![\p{L}\d])(?:minh|chủ phòng|chu phong|host|mày|may|óc|ngu|ngáo|ngao|đần|rác|cút|chó|lợn|heo|bò|tuất|cẩu|khuyển|láo|khốn|bẩn|dơ|thối|nhục|rẻ rách|phế|cặn|vô học|mất dạy|mất nết|sủa|câm|ngậm|biến|mẹ|bố|cha|má|đít|mông|vú|bướm|cu|ku|chim|dái|tinh trùng|dâm|nứng|đĩ|phò|lỏ|dỏm|phèn|bếu|béo|xấu|trẻ trâu)(?![\p{L}\d])|\*{4,})'
$GuardSafeWhitelistRx = '(?i)^(?:xin\s*ch[àa]o|hello|hi|ch[àa]o\s*(?:b[ạa]n|m[ọo]i\s*ng[ưươ]i|c[ảa]\s*ph[òo]ng)?|eo\s*xtinh|xtinh\s*h[ếe]t|b[ọo]n\s*n[àa]y\s*x[ấa]u\s*t[íi]nh.*)$'
$script:LocalIpcInitialized = $false
if ($HeadlessOnly) {
    $null = Get-AltsDbIndexed
    Write-BridgeLog "[+] /AI assistant v7 active (HEADLESS_ONLY follow=$($script:HeadlessFollowUid))."
} else {
    $r = Invoke-IpcEval $InitPollerLua
    if ($r -and $r.ok) {
        $script:LocalIpcInitialized = $true
        $null = Get-AltsDbIndexed
        Write-BridgeLog "[+] /AI assistant v5 active ($($r.result))."
    } elseif ($script:HeadlessFollowEnabled) {
        $null = Get-AltsDbIndexed
        Write-BridgeLog "[+] /AI assistant v7 active (HEADLESS_READY follow=$($script:HeadlessFollowUid); local MiniGameApp IPC not yet up)."
    } else {
        while ($true) {
            Test-ParentGoneAndShutdown
            $r = Invoke-IpcEval $InitPollerLua
            if ($r -and $r.ok) {
                $script:LocalIpcInitialized = $true
                $null = Get-AltsDbIndexed
                Write-BridgeLog "[+] /AI assistant v5 active ($($r.result))."
                break
            }
            Start-Sleep -Milliseconds 1500
        }
    }
}

$AdminActions = @(
    "kick","clearbag","kill","set_hp","heal","hurt","tp_here","tp_to","tp_home","rename",
    "fly","freeze","speed","run_speed","jump_power","launch","jump","shake","vibrate","buff","clearbuff","skin",
    "scale","team","food","god","act","time","weather","spawn_mob","spawn_item",
    "place_block","break_block","effect","say","fake_chat","mute_mic","unmute_mic","mute_chat","unmute_chat",
    "stop_cloud","start_cloud","leave_room","autokick_add","autokick_del",
    "void","lock","unlock","dog","morph","despawn","lose","cage","rainbow","autokill_add","autokill_del",
    "guard_on","guard_off","anti_map_on","anti_map_off","antimic_on","antimic_off","antimic_status",
    "botlag","crashmap","stoplag","xoanguoi",
    "miclock","micunlock","botmic_de","botmic_stop","botmic_vol","botchat_de","botchat_stop","chatma","chat_bridge_start","chat_bridge_stop","chat_bridge_status","mic_bridge_start","mic_bridge_stop","mic_bridge_status","mic_chat_bridge_start","mic_listen_only","mic_listen_private","mic_speak_only","connect_full_room","find_connect_busy",
    "music_play","music_stop","music_pause","music_resume","music_vol","music_eq","music_status","music_list",
    "toichuphong","toikhach","ketban"
)
# === HE THONG PHAN QUYEN ROLE (/AI cap role vip|mod|admin <ten/UID>) ===
$script:RolesPath = Join-Path $script:BridgeDir "mw_ai_roles.json"
$script:UserRoles = @{}
$script:DzApproved = New-Object System.Collections.Generic.HashSet[string]
$script:RoleLevels = @{ guest = 0; vip = 1; mod = 2; admin = 3; owner = 4 }
$script:RoleLabels = @{ guest = "KHÁCH"; vip = "VIP"; mod = "MOD"; admin = "ADMIN"; owner = "CHỦ PHÒNG" }

$script:PublicActions = @(
    "chat","players","help","micwho","chat_stats","guard_status","anti_map_status",
    "check_uid","check_alts","check_ig","check_discord","check_tiktok","soi_all","analyze_social","web_search","scan_rooms"
)
$script:VipExtraActions = @(
    "fly","god","heal","set_hp","run_speed","jump_power","launch","jump","scale","skin",
    "buff","clearbuff","food","team","tp_home","tp_to",
    "music_play","music_stop","music_pause","music_resume","music_vol","music_eq","music_status","music_list"
)
$script:ModExtraActions = @(
    "time","weather","tp_here","spawn_mob","spawn_item","morph","rainbow","say","rename",
    "act","effect","place_block","break_block","shake","vibrate","freeze","scan_rooms"
)
$script:AdminExtraActions = @(
    "kick","mute_mic","unmute_mic","miclock","micunlock","mute_chat","unmute_chat",
    "autokick_add","autokick_del","autokick_list","autokill_add","autokill_del",
    "void","lock","unlock","dog","despawn","lose","cage","clearbag","kill","hurt","fake_chat","ketban"
)
$script:PunishActions = @(
    "kick","kill","hurt","clearbag","mute_mic","miclock","mute_chat",
    "void","lock","dog","despawn","lose","cage","autokick_add","autokill_add",
    "freeze","shake","vibrate","fake_chat","rename"
)

function Load-AiRoles {
    $script:UserRoles = @{}
    if ($null -eq $script:DzApproved) {
        $script:DzApproved = New-Object System.Collections.Generic.HashSet[string]
    } else {
        $script:DzApproved.Clear()
    }
    if (-not (Test-Path $script:RolesPath)) { return }
    try {
        $raw = [IO.File]::ReadAllText($script:RolesPath, [Text.Encoding]::UTF8)
        if (-not $raw -or -not $raw.Trim()) { return }
        $j = $raw | ConvertFrom-Json
        if ($j -and $j.roles) {
            foreach ($prop in $j.roles.PSObject.Properties) {
                $uKey = Normalize-MwUid ([string]$prop.Name)
                $v = $prop.Value
                $rName = if ($v -and $v.role) { ([string]$v.role).ToLower() } else { "" }
                if ($uKey -and $rName -in @("vip","mod","admin")) {
                    $script:UserRoles[$uKey] = @{
                        role = $rName
                        nick = if ($v.nick) { [string]$v.nick } else { "" }
                        by   = if ($v.by) { [string]$v.by } else { $OwnerUin }
                        ts   = if ($v.ts) { [string]$v.ts } else { "" }
                    }
                    $null = $script:DzApproved.Add($uKey)
                }
            }
        }
        if ($j -and $null -ne $j.dz_approved) {
            foreach ($du in @($j.dz_approved)) {
                $ndu = Normalize-MwUid ([string]$du)
                if ($ndu) { $null = $script:DzApproved.Add($ndu) }
            }
        }
        if ($j -and $j.chat_color -and ([string]$j.chat_color -match '^(?:#c[0-9a-fA-F]{6}|#[A-Za-z])$')) {
            $script:AiChatColorTag = [string]$j.chat_color
        }
        if ($j -and $null -ne $j.botmic_vol -and ([int]$j.botmic_vol -ge 0 -and [int]$j.botmic_vol -le 200)) {
            $script:AiBotmicVol = [int]$j.botmic_vol
        }
        $script:AiActiveWatch = $null
        if ($j -and $j.active_watch -and $j.active_watch.mode -and $j.active_watch.target) {
            $awTargets = @()
            if ($j.active_watch.targets) {
                $awTargets = @($j.active_watch.targets | ForEach-Object { [string]$_ } | Where-Object { $_ })
            }
            if ($awTargets.Count -eq 0 -and $j.active_watch.target) {
                $awTargets = @([string]$j.active_watch.target)
            }
            $script:AiActiveWatch = @{
                mode       = [string]$j.active_watch.mode
                target     = [string]$j.active_watch.target
                targets    = $awTargets
                spoof      = if ($j.active_watch.spoof) { [string]$j.active_watch.spoof } else { "" }
                bridgeMode = if ($j.active_watch.bridgeMode) { [string]$j.active_watch.bridgeMode } else { "native" }
                isDe       = if ($null -ne $j.active_watch.isDe) { [bool]$j.active_watch.isDe } else { $true }
                vol        = if ($null -ne $j.active_watch.vol) { [int]$j.active_watch.vol } else { [int]$script:AiBotmicVol }
                saved_ts   = if ($null -ne $j.active_watch.saved_ts) { [int64]$j.active_watch.saved_ts } else { [int64]0 }
            }
        }
        $script:AiActiveMicBridge = $null
        if ($j -and $j.active_mic_bridge -and ($j.active_mic_bridge.target -or $j.active_mic_bridge.targets)) {
            $mbTargets = @()
            if ($j.active_mic_bridge.targets) {
                $mbTargets = @($j.active_mic_bridge.targets | ForEach-Object { [string]$_ } | Where-Object { $_ })
            }
            if ($mbTargets.Count -eq 0 -and $j.active_mic_bridge.target) {
                $mbTargets = @([string]$j.active_mic_bridge.target)
            }
            $script:AiActiveMicBridge = @{
                target     = [string]$mbTargets[0]
                targets    = $mbTargets
                isDe       = if ($null -ne $j.active_mic_bridge.isDe) { [bool]$j.active_mic_bridge.isDe } else { $true }
                vol        = if ($null -ne $j.active_mic_bridge.vol) { [int]$j.active_mic_bridge.vol } else { [int]$script:AiBotmicVol }
                saved_ts   = if ($null -ne $j.active_mic_bridge.saved_ts) { [int64]$j.active_mic_bridge.saved_ts } else { [int64]0 }
                listenOnly = if ($null -ne $j.active_mic_bridge.listenOnly) { [bool]$j.active_mic_bridge.listenOnly } else { $false }
                speakOnly  = if ($null -ne $j.active_mic_bridge.speakOnly)  { [bool]$j.active_mic_bridge.speakOnly }  else { $false }
            }
        }
        Write-BridgeLog "[ROLE-LOAD] roles=$($script:UserRoles.Count) dz_approved=$($script:DzApproved.Count) color=$($script:AiChatColorTag) vol=$($script:AiBotmicVol) watch=$(if($script:AiActiveWatch){"$($script:AiActiveWatch.mode):$($script:AiActiveWatch.target)"}else{'none'}) mic2w=$(if($script:AiActiveMicBridge){$script:AiActiveMicBridge.target}else{'none'}) path=$($script:RolesPath)"
    } catch {
        Write-BridgeLog "[ROLE-ERR] Load-AiRoles: $($_.Exception.Message)"
    }
}

function Save-AiRoles {
    try {
        $outRoles = @{}
        foreach ($kv in $script:UserRoles.GetEnumerator()) {
            $outRoles[$kv.Key] = @{
                role = [string]$kv.Value.role
                nick = [string]$kv.Value.nick
                by   = [string]$kv.Value.by
                ts   = [string]$kv.Value.ts
            }
        }
        $dzList = New-Object System.Collections.Generic.List[string]
        if ($null -ne $script:DzApproved) {
            foreach ($du in ($script:DzApproved | Sort-Object)) {
                $ndu = Normalize-MwUid ([string]$du)
                if ($ndu) { $dzList.Add($ndu) }
            }
        }
        $nowEpoch = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        if ($script:AiActiveWatch -is [hashtable]) { $script:AiActiveWatch["saved_ts"] = $nowEpoch }
        if ($script:AiActiveMicBridge -is [hashtable]) { $script:AiActiveMicBridge["saved_ts"] = $nowEpoch }
        $payload = [ordered]@{
            roles             = $outRoles
            dz_approved       = @($dzList.ToArray())
            chat_color        = $script:AiChatColorTag
            botmic_vol        = [int]$script:AiBotmicVol
            active_watch      = $script:AiActiveWatch
            active_mic_bridge = $script:AiActiveMicBridge
        }
        $json = ($payload | ConvertTo-Json -Depth 5)
        $enc = New-Object System.Text.UTF8Encoding($false)
        $tmp = $script:RolesPath + ".tmp"
        [IO.File]::WriteAllText($tmp, $json, $enc)
        try {
            Move-Item -Path $tmp -Destination $script:RolesPath -Force
        } catch {
            [IO.File]::WriteAllText($script:RolesPath, $json, $enc)
            if (Test-Path $tmp) { Remove-Item -Path $tmp -Force -ErrorAction SilentlyContinue }
        }
    } catch {
        Write-BridgeLog "[ROLE-ERR] Save-AiRoles: $($_.Exception.Message)"
    }
}

function Normalize-RoleName([string]$rawRole) {
    $r = (Remove-Diacritics ([string]$rawRole).ToLower()).Trim()
    switch -Regex ($r) {
        '^(?:admin|ad|quan\s*tri|qt|pho\s*phong|cohost|quan\s*tri\s*vien)$' { return "admin" }
        '^(?:mod|quan\s*ly|ql|dj|nhac|dieu\s*hanh)$' { return "mod" }
        '^(?:vip|ban|thanh\s*vien|tv|mem|member|than)$' { return "vip" }
        '^(?:guest|khach|none|thuong|0)$' { return "guest" }
        default { return "" }
    }
}

function Get-UserRole([string]$u) {
    $nu = Normalize-MwUid $u
    if (-not $nu) { return "guest" }
    if (Test-IsOwnerUin $nu) { return "owner" }
    if ($script:UserRoles.ContainsKey($nu)) {
        $r = [string]$script:UserRoles[$nu].role
        if ($script:RoleLevels.ContainsKey($r)) { return $r }
    }
    return "guest"
}

function Get-UserRoleLevel([string]$u) {
    $r = Get-UserRole $u
    return [int]$script:RoleLevels[$r]
}

function Get-AllowedActionsForRole([string]$role) {
    $list = New-Object System.Collections.Generic.List[string]
    foreach ($a in $script:PublicActions) { $list.Add($a) }
    if ($role -in @("vip","mod","admin","owner")) { foreach ($a in $script:VipExtraActions) { $list.Add($a) } }
    if ($role -in @("mod","admin","owner")) { foreach ($a in $script:ModExtraActions) { $list.Add($a) } }
    if ($role -in @("admin","owner")) { foreach ($a in $script:AdminExtraActions) { $list.Add($a) } }
    if ($role -eq "owner") { foreach ($a in $AdminActions) { if (-not $list.Contains($a)) { $list.Add($a) } } }
    return @($list)
}

function Test-CanUseAction([string]$callerUid, [string]$act) {
    $r = Get-UserRole $callerUid
    if ($r -eq "owner") { return $true }
    $allowed = Get-AllowedActionsForRole $r
    return ($allowed -contains $act)
}

function Test-CanTargetUid([string]$callerUid, [string]$targetUid, [string]$act) {
    if (-not $targetUid -or $targetUid -in @("0","all","others")) {
        if ($script:PunishActions -contains $act -and $targetUid -in @("all","others") -and (Get-UserRole $callerUid) -ne "owner") {
            # Non-owner Admin khong duoc kick/kill/mute hang loat toan phong
            if ($act -in @("kick","kill","clearbag","mute_mic","miclock","mute_chat","void","lock","dog","despawn","lose","cage")) { return $false }
        }
        return $true
    }
    if (Test-IsOwnerUin $callerUid) { return $true }
    if (Test-IsOwnerUin $targetUid) {
        if ($script:PunishActions -contains $act) { return $false }
        return $true
    }
    if ($script:PunishActions -contains $act) {
        $cLv = Get-UserRoleLevel $callerUid
        $tLv = Get-UserRoleLevel $targetUid
        if ($tLv -ge $cLv -and (Normalize-MwUid $targetUid) -ne (Normalize-MwUid $callerUid)) { return $false }
    }
    return $true
}

function Set-UserRole([string]$uid, [string]$roleName, [string]$nick = "", [string]$byUid = "") {
    $nu = Normalize-MwUid $uid
    if (-not $nu -or (Test-IsOwnerUin $nu)) { return $false }
    $rn = Normalize-RoleName $roleName
    if (-not $rn) { return $false }
    if ($rn -eq "guest") {
        if ($script:UserRoles.ContainsKey($nu)) { $script:UserRoles.Remove($nu); Save-AiRoles }
        return $true
    }
    $script:UserRoles[$nu] = @{
        role = $rn
        nick = if ($nick) { $nick } elseif ($RecentPlayers.ContainsKey($nu)) { [string]$RecentPlayers[$nu] } else { "" }
        by   = if ($byUid) { $byUid } else { $OwnerUin }
        ts   = (Get-Date -Format "yyyy-MM-dd HH:mm")
    }
    $null = $script:DzApproved.Add($nu)
    Save-AiRoles
    return $true
}

function Remove-UserRole([string]$uid) {
    $nu = Normalize-MwUid $uid
    if (-not $nu) { return $false }
    if ($script:UserRoles.ContainsKey($nu)) {
        $script:UserRoles.Remove($nu)
        Save-AiRoles
        return $true
    }
    return $false
}

function Get-RoleListSummary {
    if ($script:UserRoles.Count -eq 0) {
        return @("Chưa cấp role cho ai. Gõ: /AI cap role vip|mod|admin <tên hoặc UID> để cấp quyền.")
    }
    $buckets = @{ admin = (New-Object System.Collections.Generic.List[string]); mod = (New-Object System.Collections.Generic.List[string]); vip = (New-Object System.Collections.Generic.List[string]) }
    foreach ($kv in $script:UserRoles.GetEnumerator()) {
        $rn = [string]$kv.Value.role
        $nm = if ($kv.Value.nick) { [string]$kv.Value.nick } elseif ($RecentPlayers.ContainsKey($kv.Key)) { [string]$RecentPlayers[$kv.Key] } else { "UID" }
        if ($buckets.ContainsKey($rn)) { $buckets[$rn].Add("$nm($($kv.Key))") }
    }
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($rk in @("admin","mod","vip")) {
        if ($buckets[$rk].Count -gt 0) {
            $lbl = $script:RoleLabels[$rk]
            $s = "[$lbl ($($buckets[$rk].Count))]: " + ($buckets[$rk] -join ", ")
            if ($s.Length -gt 188) { $s = $s.Substring(0, 185) + "..." }
            $lines.Add($s)
        }
    }
    return @($lines)
}

function Get-RoleGuideLines([string]$topic, [string]$callerUid = "") {
    $t = (Remove-Diacritics ([string]$topic).ToLower()).Trim()
    if (-not $t -or $t -in @("help","huong dan","hd","lenh","menu","auto")) {
        $t = Get-UserRole $callerUid
    }
    switch -Regex ($t) {
        '^(?:role|cap\s*role|phan\s*quyen|quyen)$' {
            return @(
                "[HƯỚNG DẪN CẤP ROLE] Bậc quyền: VIP (tự buff + nhạc) < MOD (+ thời tiết/spawn/kéo/biến hình) < ADMIN (+ kick/khóa chat/khóa mic/phạt).",
                "Cấp quyền: /AI cap role vip|mod|admin <tên/UID> | Gỡ: /AI go role <tên/UID> | Xem DS: /AI ds role | Xem lệnh bậc: /AI lenh vip|mod|admin|khach."
            )
        }
        '^(?:guest|khach|thanh\s*vien|tv|member)$' {
            return @(
                "[LỆNH KHÁCH] Hỏi đáp: /AI <câu hỏi> | Tra mạng: /AI tra <từ khóa> | Phòng đang mở: /AI phong dang mo | Xem mic: /AI ai mic.",
                "[TRA HỒ SƠ] Mini World: /AI check tt <tên/UID> | Soi tất cả: /AI soi <tên/UID> | IG: /AI tra ig <user/link> | Discord: /AI tra dis <ID/user/invite> | TikTok: /AI check tiktok <user/link>."
            )
        }
        '^(?:vip)$' {
            return @(
                "[LỆNH VIP] Dùng mọi lệnh Khách (không cần xác nhận) + Mở nhạc: /AI mo nhac <tên bài>, /AI vol <0-100>, /AI tat nhac.",
                "[BUFF & VUI VIP] /AI bay on|off, /AI bat tu on|off, /AI hoi mau, /AI toc do <số>, /AI chinh x3 (size), /AI skin <ID>, /AI ve home, /AI tp toi <tên>."
            )
        }
        '^(?:mod|quan\s*ly|ql|dj)$' {
            return @(
                "[LỆNH MOD] Dùng mọi lệnh VIP + Nhạc + Điều khiển phòng: /AI troi toi|sang|mua|nang, /AI keo <tên> ra day, /AI bien <tên> thanh ga|cho|rong.",
                "[SPAWN & HIỆU ỨNG] /AI goi 5 con rong, /AI spawn item <ID> <số>, /AI dong bang <tên>, /AI rung man hinh <tên>, /AI xoa quai, /AI reset <tên>."
            )
        }
        '^(?:admin|ad|quan\s*tri|qt)$' {
            return @(
                "[LỆNH ADMIN] Dùng mọi lệnh MOD + Quản trị: /AI kick <tên>, /AI khoa chat <tên>, /AI mo chat <tên>, /AI khoa mic <tên>, /AI mo mic <tên>.",
                "[PHẠT & HỖ TRỢ] /AI kill <tên>, /AI xoa tui <tên>, /AI khoa chan <tên>, /AI tha <tên>, /AI nhot long <tên>, /AI ket ban <tên> (không đụng Chủ phòng/cấp trên)."
            )
        }
        default {
            return @(
                "[HƯỚNG DẪN CHỦ PHÒNG] Toàn quyền: kick/kill/khóa chat & mic | /AI noi chat <UID1..4> | /AI noi 4 map [UID1..4] (loa tổng) | /AI noi mic <UID1..4> (2 chiều) | /AI nghe <UID1..4> | /AI vol mic <0-200>.",
                "[CẤP ROLE NHANH] /AI cap role vip|mod|admin <tên/UID> | /AI go role <tên/UID> | /AI ds role | Xem chi tiết từng bậc: /AI lenh khach|vip|mod|admin."
            )
        }
    }
}

Load-AiRoles

$script:IsHost = $true          # mac dinh: luon mo quyen, khong phan biet chu/khach
$script:RoleOverride = $true
$script:RoomOwner = ""
$script:DefendMsgs = @(
    [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("Q2jhu6cgcGjDsm5nIE1pbmhoaCYgY2jGoWkgdGF5IHPhuqFjaCBz4bq9LCBtw6xuaCBuZ+G7k2kgxJHDonkgY+G6oyBuZ8OgeSBjaMawYSB0aOG6pXkgZ8OsIGzhuqEuIENoZWF0IGzDoCBnw6wgbcOsbmggY8OybiBraMO0bmcgcsO1Lg==")),
    [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("TsOzaSBuaOG7jyBuw6g6IMO0bmcgY2jhu6cgcGjDsm5nIG7DoHkgaGnhu4FuIGzhuq9tLCBraMO0bmcgYmnhur90IGNoZWF0IGzDoCBnw6wgxJHDonUuIELhuqFuIGjhu49pIGzhu5luIG5nxrDhu51pIHLhu5NpLg==")),
    [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("TWluaCBsw6AgbmfGsOG7nWkgY2jGoWkgxJHDoG5nIGhvw6BuZywgY2jhu4kgYmnhur90IHjDonkgbmjDoCB24bubaSBjaMahaSBjw7luZyBt4buNaSBuZ8aw4budaS4gTeG6pXkgY8OhaSBraWEg4buVbmcgbcO5IHThu4t0Lg=="))
)
$script:DefendCooldown = @{}
$script:DefendRx = 'cheat|hack|gian lan|an gian|menu mod|mod menu|dung tool|xai cheat|dung hack|choi hack|xai che|xai tool|cheat khong|co hack'
$script:MicLockAll = $false
$script:AiMood = "tu_do"
$script:MicTargets = @{}
$script:HeadlessMicLockedUids = New-Object System.Collections.Generic.HashSet[string]
$script:HeadlessMicLockCh = ""
# Clean up orphaned mw_chatwatch.exe --follow or mw_voice.exe --guard left behind by a dead bridge parent
try {
    $livePidsBoot = New-Object System.Collections.Generic.HashSet[int]
    foreach ($gp in @(Get-Process -ErrorAction SilentlyContinue)) { [void]$livePidsBoot.Add($gp.Id) }
    $orphans = @(Get-CimInstance Win32_Process -Filter "Name='mw_chatwatch.exe' OR Name='mw_voice.exe' OR Name='mw_voice_relay.exe'" -ErrorAction SilentlyContinue |
        Where-Object {
            ($_.CommandLine -like '*--follow*' -or $_.CommandLine -like '*--guard*') -and
            (-not $livePidsBoot.Contains([int]$_.ParentProcessId))
        })
    foreach ($orp in $orphans) {
        try {
            Stop-Process -Id $orp.ProcessId -Force -ErrorAction SilentlyContinue
            Write-BridgeLog "[BOOT-CLEAN] Killed orphan $($orp.Name) pid=$($orp.ProcessId) deadParent=$($orp.ParentProcessId)"
        } catch {}
    }
} catch {}
$History = New-Object System.Collections.Generic.List[string]
$OwnerHistory = New-Object System.Collections.Generic.List[string]
$GuestHistory = New-Object System.Collections.Generic.List[string]
$PlayerMemory = @{}
$RecentCmds = @{}
$GuardCooldown = @{}
$GuardStrikes = @{}
$GuardMuted = New-Object System.Collections.Generic.HashSet[string]
$GuardWarnLimit = 3
$PendingGuestCmd = @{}
$RecentPlayers = @{}
$AutoKickSet = New-Object System.Collections.Generic.HashSet[string]
$AutoKickLast = @{}
$AutoKillSet = New-Object System.Collections.Generic.HashSet[string]
$lastReply = [DateTime]::MinValue
$script:LastActivityUtc = [DateTime]::UtcNow
$tickCount = 0
$script:AiWatchRestored = $false
# Clean any stale auto-noimic whitelist entry left by a previous killed session
try { Set-AutoNoimicWhitelist "" } catch {}
try {
    [AppDomain]::CurrentDomain.add_UnhandledException({
        param($sender, $ev)
        try {
            $exMsg = if ($ev -and $ev.ExceptionObject) { $ev.ExceptionObject.ToString() } else { "unknown" }
            [System.IO.File]::AppendAllText($LogFile, "[$([DateTime]::Now.ToString('HH:mm:ss'))] [FATAL-CLR] $exMsg`r`n", (New-Object System.Text.UTF8Encoding($false)))
        } catch {}
    })
} catch {}
while ($true) {
    try {
    $tickCount++
    if (($tickCount % 6) -eq 1) { Test-ParentGoneAndShutdown }
    $hasAnyRoomCtx = ($script:HeadlessAiActive -and [MwHeadlessAiFollower]::IsAlive()) -or ((-not $HeadlessOnly) -and $script:LocalIpcInitialized -and $script:RoomOwner -match '^\d{5,}$')
    if ((-not $script:AiWatchRestored) -and $tickCount -ge 2 -and ($hasAnyRoomCtx -or (-not ($script:AiActiveWatch -or $script:AiActiveMicBridge)))) {
        $script:AiWatchRestored = $true
        $nowEp = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $rolesFileAge = 999999
        try {
            if (Test-Path $script:RolesPath) {
                $rolesFileAge = [int64][Math]::Max(0, ([DateTime]::UtcNow - (Get-Item $script:RolesPath).LastWriteTimeUtc).TotalSeconds)
            }
        } catch {}
        if ($script:AiActiveWatch -and $script:AiActiveWatch.target) {
            $awAge = if ($script:AiActiveWatch.saved_ts -and [int64]$script:AiActiveWatch.saved_ts -gt 0) { $nowEp - [int64]$script:AiActiveWatch.saved_ts } else { $rolesFileAge }
            if ($awAge -gt 1500) {
                Write-BridgeLog "[AI-WATCH-RESTORE] Skipped stale $($script:AiActiveWatch.mode) (${awAge}s old) -> cleared"
                $script:AiActiveWatch = $null
                Save-AiRoles
            } else {
                try {
                    $awMode = [string]$script:AiActiveWatch.mode
                    $awTgt  = [string]$script:AiActiveWatch.target
                    $awDe   = [bool]$script:AiActiveWatch.isDe
                    if ($awMode -eq "botmic") {
                        $rMsg = Start-AiBotmic $awTgt "" $awDe "" $RecentPlayers
                        Write-BridgeLog "[AI-WATCH-RESTORE] botmic $awTgt -> $rMsg"
                    } elseif ($awMode -eq "botchat") {
                        $rMsg = Start-AiBotchat $awTgt "" $awDe $false "" $RecentPlayers $false
                        Write-BridgeLog "[AI-WATCH-RESTORE] botchat $awTgt -> $rMsg"
                    } elseif ($awMode -eq "noichat") {
                        $awModeB = if ($script:AiActiveWatch.bridgeMode) { [string]$script:AiActiveWatch.bridgeMode } else { "native" }
                        $awAllTgts = if ($script:AiActiveWatch.targets -and $script:AiActiveWatch.targets.Count -gt 0) {
                            ($script:AiActiveWatch.targets -join " ")
                        } else { $awTgt }
                        $rMsg = Start-AiChatBridge $awAllTgts $awModeB "" $RecentPlayers
                        Write-BridgeLog "[AI-WATCH-RESTORE] noichat [$awAllTgts] ($awModeB) -> $rMsg"
                    }
                } catch {
                    Write-BridgeLog "[AI-WATCH-RESTORE] ERR: $($_.Exception.Message)"
                }
            }
        }
        if ($script:AiActiveMicBridge -and ($script:AiActiveMicBridge.target -or $script:AiActiveMicBridge.targets)) {
            $mbAge = if ($script:AiActiveMicBridge.saved_ts -and [int64]$script:AiActiveMicBridge.saved_ts -gt 0) { $nowEp - [int64]$script:AiActiveMicBridge.saved_ts } else { $rolesFileAge }
            if ($mbAge -gt 1500) {
                Write-BridgeLog "[AI-WATCH-RESTORE] Skipped stale noimic (${mbAge}s old) -> cleared"
                $script:AiActiveMicBridge = $null
                Save-AiRoles
            } else {
                try {
                    $mbAll = if ($script:AiActiveMicBridge.targets -and $script:AiActiveMicBridge.targets.Count -gt 0) {
                        ($script:AiActiveMicBridge.targets -join " ")
                    } else { [string]$script:AiActiveMicBridge.target }
                    $mbLo = if ($script:AiActiveMicBridge.listenOnly) { [bool]$script:AiActiveMicBridge.listenOnly } else { $false }
                    $mbSo = if ($script:AiActiveMicBridge.speakOnly)  { [bool]$script:AiActiveMicBridge.speakOnly }  else { $false }
                    $rMb = Start-AiMicBridge $mbAll "" "" $RecentPlayers $false $mbLo $false $mbSo
                    Write-BridgeLog "[AI-WATCH-RESTORE] noimic(lo=$mbLo,so=$mbSo) [$mbAll] -> $rMb"
                } catch {
                    Write-BridgeLog "[AI-WATCH-RESTORE] noimic ERR: $($_.Exception.Message)"
                }
            }
        }
    }
    if (($tickCount % 120) -eq 60) { Save-AiBrain $false; Save-SocialDb $false }
    Drain-AiBotchatToClient
    $mNotices = [MwMusicPlayer]::DrainNotices()
    if ($mNotices -and $mNotices.Count -gt 0) {
        foreach ($mn in $mNotices) {
            if ($mn) {
                $null = Send-YellowRoomChat $mn
                Write-BridgeLog "[MUSIC-MSG] $mn"
            }
        }
    }
    if (($tickCount % 300) -eq 1) {
        try {
            $dnsProcs = [System.Diagnostics.Process]::GetProcessesByName("mw_dnsfix")
            $hasDns = ($dnsProcs -and $dnsProcs.Length -gt 0)
            foreach ($dp in $dnsProcs) { try { $dp.Dispose() } catch {} }
            if (-not $hasDns) {
                $dnsExe = Join-Path $script:BridgeDir "mw_dnsfix.exe"
                if (Test-Path $dnsExe) {
                    Start-Process -FilePath $dnsExe -WorkingDirectory $script:BridgeDir -WindowStyle Hidden -ErrorAction SilentlyContinue
                    Write-BridgeLog "[DNSFIX] auto-started mw_dnsfix.exe"
                }
            }
        } catch {}
    }
    if (($tickCount % 80) -eq 1) {
        if ((-not $HeadlessOnly) -and (-not $script:LocalIpcInitialized)) {
            $rInitLate = Invoke-IpcEval $InitPollerLua
            if ($rInitLate -and $rInitLate.ok) {
                $script:LocalIpcInitialized = $true
                Write-BridgeLog "[+] Local MiniGameApp IPC attached ($($rInitLate.result))."
            }
        }
        $ri = Invoke-IpcEval $GetRoomInfoLua
        if ($ri -and $ri.ok -and $ri.result) {
            $riTxt = [string]$ri.result
            $owner = ""
            foreach ($kv in ($riTxt -split '\|')) {
                $p = $kv -split '=', 2
                if ($p.Length -ne 2) { continue }
                if ($p[0] -eq 'my_uin' -and $p[1] -match '^\d{5,}$') {
                    $lu = Normalize-MwUid $p[1]
                    if ($lu -and $lu -ne $script:LocalClientUin) {
                        $script:LocalClientUin = $lu
                        Write-BridgeLog "[OWNER-SYNC] localClientUin=$lu (primary=$OwnerUin)"
                    }
                } elseif ($p[0] -eq 'my_nick' -and $p[1]) {
                    $script:LocalClientNick = $p[1]
                } elseif ($p[0] -match 'owner|host' -and $p[1] -match '^\d{5,}$') { $owner = Normalize-MwUid $p[1] }
            }
            $wasHost = $script:IsHost
            $wasOwner = $script:RoomOwner
            if ($owner -or (-not $script:HeadlessAiActive)) {
                $script:RoomOwner = $owner
            }
            if ($owner -or ($riTxt -match 'cg_isHost=')) { $script:LastLocalInRoomUtc = [DateTime]::UtcNow }
            if ($script:RoleOverride -ne $null) { $script:IsHost = $script:RoleOverride }
            elseif ($owner) { $script:IsHost = (Test-IsOwnerUin $owner) }
            if ($wasHost -ne $script:IsHost -or $wasOwner -ne $script:RoomOwner) {
                Write-BridgeLog "[ROLE] isHost=$($script:IsHost) roomOwner='$($script:RoomOwner)' probe=$riTxt"
            }
        }
        # Auto-rebind LOCAL Mix-Minus voice node on room change OR auto-heal if a node exited unexpectedly (works in both PC & Headless!)
        if ([MwAiVoiceHub]::IsActive()) {
            $curChanNow = Get-CurrentYouMeChannel
            $hubLocChan = [MwAiVoiceHub]::GetLocalChannelId()
            if ($curChanNow -and $hubLocChan -and ($curChanNow -ine $hubLocChan)) {
                $remActive = @([MwAiVoiceHub]::GetRemoteOwners())
                if ($remActive.Count -gt 0) {
                    $wasLo = [MwAiVoiceHub]::IsListenOnly()
                    $wasSo = [MwAiVoiceHub]::IsSpeakOnly()
                    Write-BridgeLog "[AI-MICBRIDGE] Local room YouMe changed ($hubLocChan -> $curChanNow, lo=$wasLo, so=$wasSo), auto-rebinding LOCAL..."
                    $null = Start-AiMicBridge ($remActive -join " ") "" "" $RecentPlayers $false $wasLo $false $wasSo
                }
            }
        } elseif ($script:AiWatchRestored -and $script:AiActiveMicBridge -and ($script:AiActiveMicBridge.target -or $script:AiActiveMicBridge.targets)) {
            $nowHeal = [DateTime]::UtcNow
            if (-not $script:LastMicHealUtc -or ($nowHeal - $script:LastMicHealUtc).TotalSeconds -ge 15.0) {
                $script:LastMicHealUtc = $nowHeal
                $curChanHeal = Get-CurrentYouMeChannel
                if ($curChanHeal) {
                    $mbHeal = if ($script:AiActiveMicBridge.targets -and $script:AiActiveMicBridge.targets.Count -gt 0) {
                        ($script:AiActiveMicBridge.targets -join " ")
                    } else { [string]$script:AiActiveMicBridge.target }
                    $healLo = if ($script:AiActiveMicBridge.listenOnly) { [bool]$script:AiActiveMicBridge.listenOnly } else { $false }
                    $healSo = if ($script:AiActiveMicBridge.speakOnly)  { [bool]$script:AiActiveMicBridge.speakOnly }  else { $false }
                    Write-BridgeLog "[AI-MICBRIDGE] Auto-healing inactive Mix-Minus hub (lo=$healLo, so=$healSo, $mbHeal)..."
                    $rHeal = Start-AiMicBridge $mbHeal "" "" $RecentPlayers $false $healLo $false $healSo
                    Write-BridgeLog "[AI-MICBRIDGE] Auto-heal result: $rHeal"
                }
            }
        }
    }
    if (($script:MicLockAll -or ($script:MicTargets -and $script:MicTargets.Count -gt 0)) -and ($tickCount % 15 -eq 0)) {
        if (-not $script:HeadlessAiActive) {
            if ($script:MicLockAll) {
                $rkM = Invoke-IpcEval $GetRosterLua
                if ($rkM -and $rkM.ok -and $rkM.result) {
                    foreach ($entryM in ([string]$rkM.result -split '\|')) {
                        $epM = $entryM -split '=', 2
                        if ($epM.Length -eq 2 -and $epM[0] -match '^\d{5,}$') {
                            $nuM = Normalize-MwUid $epM[0]
                            if ($nuM -and (-not (Test-IsOwnerUin $nuM))) {
                                $null = Invoke-MwSendMode "mute_mic" $nuM
                            }
                        }
                    }
                }
            } else {
                foreach ($uM in @($script:MicTargets.Keys)) { $null = Invoke-MwSendMode "mute_mic" ([string]$uM) }
            }
        } elseif ($script:MicLockAll -and [MwHeadlessAiFollower]::IsAlive()) {
            $curYmM = Get-CurrentYouMeChannel
            if ($curYmM -and $curYmM -ne $script:HeadlessMicLockCh) {
                $script:HeadlessMicLockCh = $curYmM
                $script:HeadlessMicLockedUids.Clear()
            }
            if ($curYmM -and $script:HeadlessRoomPlayers.Count -gt 0) {
                $newJoinLock = New-Object System.Collections.Generic.List[string]
                foreach ($huK in @($script:HeadlessRoomPlayers.Keys)) {
                    $nuH = Normalize-MwUid ([string]$huK)
                    if ($nuH -and (-not (Test-IsOwnerUin $nuH)) -and (-not $script:HeadlessMicLockedUids.Contains($nuH))) {
                        $newJoinLock.Add($nuH)
                    }
                }
                if ($newJoinLock.Count -gt 0) {
                    $bResH = Invoke-HeadlessVoiceCtrlBatch "mute_mic" ($newJoinLock.ToArray()) 3600
                    foreach ($uH in $newJoinLock) {
                        if ($bResH.ContainsKey($uH) -and $bResH[$uH] -like "OK_*") {
                            [void]$script:HeadlessMicLockedUids.Add($uH)
                            Write-BridgeLog "[MICLOCK-HEADLESS-AUTO] locked newcomer $uH -> $($bResH[$uH])"
                        }
                    }
                }
            }
        }
    }
    if ($script:Flood) {
        if ((Get-Date) -lt $script:Flood.until) {
            $null = Invoke-RoomAction "flood" (Get-ActiveOwnerUin) $script:Flood.target $script:Flood.mob ([string]$script:Flood.per)
        } else {
            Write-BridgeLog "[FLOOD] het han sau $($script:Flood.secs)s"
            $script:Flood = $null
        }
    }
    if (($AutoKickSet.Count -gt 0 -or $AutoKillSet.Count -gt 0) -and ($tickCount % 4 -eq 0)) {
        if ($script:HeadlessAiActive) {
            if ($AutoKickSet.Count -gt 0) {
                $nowAk = [DateTime]::UtcNow
                foreach ($eu in @($AutoKickSet)) {
                    if ($script:HeadlessRoomPlayers.ContainsKey($eu) -and (-not (Test-IsOwnerUin $eu))) {
                        if (-not $AutoKickLast.ContainsKey($eu) -or ($nowAk - $AutoKickLast[$eu]).TotalSeconds -ge 6.0) {
                            $AutoKickLast[$eu] = $nowAk
                            $euNick = [string]$script:HeadlessRoomPlayers[$eu]
                            $akRes = Invoke-MwKickCombo $eu
                            if ($akRes -like "OK_*") { $script:HeadlessRoomPlayers.Remove($eu) }
                            Write-BridgeLog "[AUTOKICK-HEADLESS] kicked $eu ($euNick) -> $akRes"
                        }
                    }
                }
            }
        } else {
            $rkRes = Invoke-IpcEval $GetRosterLua
            if ($rkRes -and $rkRes.ok -and $rkRes.result) {
                foreach ($entry in ([string]$rkRes.result -split '\|')) {
                    $ep = $entry -split '=', 2
                    if ($ep.Length -eq 2) {
                        $eu = Normalize-MwUid $ep[0]
                        if (-not $eu) { continue }
                        $RecentPlayers[$eu] = $ep[1]
                        if ($AutoKickSet.Contains($eu) -and (-not (Test-IsOwnerUin $eu))) {
                            $nowAk = [DateTime]::UtcNow
                            if (-not $AutoKickLast.ContainsKey($eu) -or ($nowAk - $AutoKickLast[$eu]).TotalSeconds -ge 4.0) {
                                $AutoKickLast[$eu] = $nowAk
                                $null = Invoke-RoomAction "kick" (Get-ActiveOwnerUin) $eu "ban" ""
                                $null = Invoke-MwSendMode "kick" $eu
                                Write-BridgeLog "[AUTOKICK] kicked $eu ($($ep[1]))"
                            }
                        }
                        if ($AutoKillSet.Contains($eu) -and (-not (Test-IsOwnerUin $eu))) {
                            $null = Invoke-RoomAction "kill" (Get-ActiveOwnerUin) $eu "" ""
                        }
                    }
                }
            }
        }
    }
    Ensure-HeadlessAiFollower
    $res = Invoke-IpcPollFast
    if ((-not $res) -and $script:HeadlessAiActive) {
        $res = Poll-HeadlessAiFollower
    }
    if ($res -and $res.ok -and $res.result) {
        $script:LastActivityUtc = [DateTime]::UtcNow
        $val = [string]$res.result
        if ($val -eq "NEED_INIT") {
            $r2 = Invoke-IpcEval $InitPollerLua
            if ($script:AiChatBridgeOn) { Sync-LuaChatBridgeFlag $true }
            Write-BridgeLog "[*] Re-initialized assistant v13 ($($r2.result))."
            continue
        }
        if ($val.StartsWith("OWNCHAT`t")) {
            $op = $val -split "`t", 4
            if ($op.Length -eq 4) {
                $oUin = Normalize-MwUid $op[1]
                if (-not $oUin -or $oUin -eq "0") { $oUin = Get-ActiveOwnerUin }
                $oSpk = $op[2].Trim()
                if (-not $oSpk) {
                    $oSpk = if ($script:LocalClientNick) { $script:LocalClientNick } else { "Minhhh&" }
                }
                $oTxt = $op[3].Trim()
                if ($oTxt) {
                    Forward-LocalChatToRemoteBridge $oUin $oSpk $oTxt
                }
            }
            continue
        }
        if ($val.StartsWith("GUARD`t")) {
            $gp = $val -split "`t", 4
            $reInject = $null
            if ($gp.Length -eq 4) {
                $gUin = Normalize-MwUid $gp[1]
                $gSpk = $gp[2]
                $gTxt = $gp[3].Trim()
                # Tu dong bao ve chu phong khi co ai hoi/nghi ngo cheat
                if ($gUin -and (-not (Test-IsOwnerUin $gUin)) -and $gTxt) {
                    $gNorm = ((Remove-Diacritics $gTxt).ToLower() -replace '[^a-z0-9 ]', ' ')
                    if ($gNorm -match $script:DefendRx) {
                        $nowD = [DateTime]::UtcNow
                        if (-not $script:DefendCooldown.ContainsKey($gUin) -or ($nowD - $script:DefendCooldown[$gUin]).TotalSeconds -ge 30.0) {
                            $script:DefendCooldown[$gUin] = $nowD
                            $dMsg = $script:DefendMsgs[(Get-Random -Maximum $script:DefendMsgs.Count)]
                            $null = Send-YellowRoomChat $dMsg
                            Write-BridgeLog "[DEFEND] $gSpk ($gUin): '$gTxt' -> sent"
                        }
                    }
                }
                if ($gUin -and (-not (Test-IsOwnerUin $gUin)) -and $PendingGuestCmd.ContainsKey($gUin)) {
                    $savedEntry = $PendingGuestCmd[$gUin]
                    $savedQ = if ($savedEntry -is [hashtable]) { [string]$savedEntry.q } else { [string]$savedEntry }
                    $PendingGuestCmd.Remove($gUin)
                    if (($gTxt -match $DzYesRx) -and (-not ($gTxt -match $DzNoRx))) {
                        $null = $script:DzApproved.Add($gUin)
                        Save-AiRoles
                        $okMsg = ($DzOkFmt -f $gSpk)
                        $null = Send-YellowRoomChat $okMsg
                        Write-BridgeLog "[DZ-GATE] APPROVED $gSpk ($gUin) reply='$gTxt' -> running '$savedQ'"
                        Start-Sleep -Milliseconds 200
                        $reInject = "$gUin`t$gSpk`t$savedQ"
                    } else {
                        $noMsg = ($DzNoFmt -f $gSpk)
                        $null = Send-YellowRoomChat $noMsg
                        Write-BridgeLog "[DZ-GATE] REJECTED $gSpk ($gUin) reply='$gTxt'"
                    }
                }
                if ($GuardEnabled -and (-not $reInject)) {
                    if ($gUin -and (-not (Test-IsOwnerUin $gUin))) {
                        $nowG = [DateTime]::UtcNow
                        if (-not $GuardCooldown.ContainsKey($gUin) -or ($nowG - $GuardCooldown[$gUin]).TotalSeconds -ge 3.0) {
                            $verdict = $null
                            $gNormGuard = Get-GuardNormalizedText $gTxt
                            $verdict = Test-GuardInstantToxic $gTxt $gNormGuard
                            $isSafeChat = ($gTxt.Trim() -match $GuardSafeWhitelistRx) -or ($gNormGuard -and $gNormGuard -match '^(?:xin chao|hi|hello|alo|ok|oke|co|khong|ko|yes|no)$')
                            if ((-not $verdict) -and (-not $isSafeChat) -and $GuardUseAi -and ($gTxt -match $GuardSuspectRx -or ($gNormGuard -and $gNormGuard -match $GuardSuspectRx))) {
                                $ctxChat = Get-RecentRoomChat
                                $verdict = Test-IsToxic $gSpk $gTxt $ctxChat
                            }
                            if ($verdict) {
                                Write-BridgeLog "[GUARD] $gSpk ($gUin): '$gTxt' -> toxic=$($verdict.toxic) ($($verdict.reason))"
                                if ($verdict.toxic) {
                                    $GuardCooldown[$gUin] = $nowG
                                    $strikes = if ($GuardStrikes.ContainsKey($gUin)) { [int]$GuardStrikes[$gUin] + 1 } else { 1 }
                                    $GuardStrikes[$gUin] = $strikes
                                    if ($strikes -le $GuardWarnLimit) {
                                        Write-BridgeLog "[GUARD-WARN] $gSpk ($gUin) strike $strikes/$GuardWarnLimit"
                                        $null = Send-YellowRoomChat "[Vệ sĩ AI] Nhắc nhở $gSpk ($gUin) lần ${strikes}/${GuardWarnLimit}: hạn chế $($verdict.reason), quá $GuardWarnLimit lần sẽ bị khóa chat."
                                    } elseif ($script:HeadlessAiActive) {
                                        Write-BridgeLog "[GUARD-HEADLESS] $gSpk ($gUin) strike $strikes (>$GuardWarnLimit): $($verdict.reason) (chat-mute requires PC host)"
                                        $null = Send-YellowRoomChat "[Vệ sĩ AI] Cảnh báo $gSpk ($gUin) vi phạm lần ${strikes}: $($verdict.reason) (chế độ Headless không khóa mõm Lua)."
                                    } else {
                                        $mRes = Invoke-PureMuteChat $gUin $true $gSpk
                                        Write-BridgeLog "[GUARD-MUTE] $gSpk ($gUin) strike $strikes (>$GuardWarnLimit) -> $mRes (chat-only, nothing else)"
                                        if ($mRes -and $mRes -notmatch '^ERR' -and (-not $GuardMuted.Contains($gUin))) {
                                            $null = $GuardMuted.Add($gUin)
                                            $null = Send-YellowRoomChat "[Vệ sĩ AI] Đã khóa chat $gSpk ($gUin) (chửi quá ${GuardWarnLimit} lần): $($verdict.reason)"
                                        }
                                    }
                                } else {
                                    Learn-FromRoomChat $gUin $gSpk $gTxt $false
                                }
                            } else {
                                Learn-FromRoomChat $gUin $gSpk $gTxt $false
                            }
                        }
                    }
                }
            }
            if ($reInject) {
                $val = $reInject
            } else {
                if ($gp.Length -eq 4 -and $gTxt) {
                    Forward-LocalChatToRemoteBridge $gUin $gSpk $gTxt
                }
                continue
            }
        }
        $parts = $val -split "`t", 3
        if ($parts.Length -eq 3) {
            $uin = Normalize-MwUid $parts[0]
            $spk = $parts[1]
            $q = $parts[2]
            if ((-not (Test-IsOwnerUin $uin)) -and ((Get-UserRoleLevel $uin) -eq 0) -and (-not $script:DzApproved.Contains($uin))) {
                if ($PendingGuestCmd.ContainsKey($uin)) {
                    $savedEntry = $PendingGuestCmd[$uin]
                    $savedQ = if ($savedEntry -is [hashtable]) { [string]$savedEntry.q } else { [string]$savedEntry }
                    $PendingGuestCmd.Remove($uin)
                    if (($q -match $DzYesRx) -and (-not ($q -match $DzNoRx))) {
                        $null = $script:DzApproved.Add($uin)
                        Save-AiRoles
                        $okMsg = ($DzOkFmt -f $spk)
                        $null = Send-YellowRoomChat $okMsg
                        Write-BridgeLog "[DZ-GATE] APPROVED $spk ($uin) reply='/ai $q' -> running '$savedQ'"
                        Start-Sleep -Milliseconds 200
                        $q = $savedQ
                    } else {
                        $noMsg = ($DzNoFmt -f $spk)
                        $null = Send-YellowRoomChat $noMsg
                        Write-BridgeLog "[DZ-GATE] REJECTED $spk ($uin) reply='/ai $q'"
                        continue
                    }
                } else {
                    $PendingGuestCmd[$uin] = @{ q = $q; ts = [DateTime]::UtcNow }
                    $askMsg = ($DzAskFmt -f $spk)
                    $null = Send-YellowRoomChat $askMsg
                    Write-BridgeLog "[DZ-GATE] ASKED $spk ($uin) for pending='$q'"
                    continue
                }
            }
            $dedupKey = "$uin|$($q.ToLower())"
            $nowUtc = [DateTime]::UtcNow
            if ($RecentCmds.ContainsKey($dedupKey) -and ($nowUtc - $RecentCmds[$dedupKey]).TotalSeconds -lt 20.0) {
                continue
            }
            if (($nowUtc - $lastReply).TotalSeconds -ge $CooldownSec) {
                $RecentCmds[$dedupKey] = $nowUtc
                $lastReply = $nowUtc
                $rosterRes = if ($script:HeadlessAiActive) { $null } else { Invoke-IpcEval $GetRosterLua }
                $roster = if ($rosterRes -and $rosterRes.ok) { [string]$rosterRes.result } else { "" }
                if ((-not $roster) -and $script:HeadlessAiActive) {
                    $srcMap = if ($script:HeadlessRoomPlayers.Count -gt 0) { $script:HeadlessRoomPlayers } else { $RecentPlayers }
                    if ($srcMap.Count -gt 0) {
                        $roster = (@($srcMap.GetEnumerator() | ForEach-Object { "$($_.Key)=$([string]$_.Value -replace '[\|\r\n]', ' ')" }) -join '|')
                    }
                }
                if ((-not $script:HeadlessAiActive) -and $roster -match '^(\d{5,})=([^|]*)') {
                    $luR = Normalize-MwUid $Matches[1]
                    if ($luR -and $luR -ne $script:LocalClientUin) {
                        $script:LocalClientUin = $luR
                        $script:LocalClientNick = $Matches[2]
                        Write-BridgeLog "[OWNER-SYNC] localClientUin=$luR nick=$($Matches[2])"
                    }
                }
                $curSet = New-Object System.Collections.Generic.HashSet[string]
                foreach ($entry in ($roster -split '\|')) {
                    $ep = $entry -split '=', 2
                    if ($ep.Length -eq 2) {
                        $nu = Normalize-MwUid $ep[0]
                        if ($nu) { $RecentPlayers[$nu] = $ep[1]; $null = $curSet.Add($nu) }
                    }
                }
                if ($RecentPlayers.Count -gt 200) {
                    foreach ($rkOld in @($RecentPlayers.Keys)) {
                        if (-not $curSet.Contains($rkOld) -and $RecentPlayers.Count -gt 120) { $RecentPlayers.Remove($rkOld) }
                    }
                }
                if ($RecentCmds.Count -gt 200) {
                    foreach ($ckOld in @($RecentCmds.Keys)) {
                        if (($nowUtc - $RecentCmds[$ckOld]).TotalSeconds -gt 120.0) { $RecentCmds.Remove($ckOld) }
                    }
                }
                if ($PlayerMemory.Count -gt 150) {
                    foreach ($pmOld in @($PlayerMemory.Keys)) {
                        if (-not $curSet.Contains($pmOld) -and $PlayerMemory.Count -gt 100) { $PlayerMemory.Remove($pmOld) }
                    }
                }
                if ($GuardCooldown.Count -gt 200) {
                    foreach ($gcOld in @($GuardCooldown.Keys)) {
                        if (($nowUtc - $GuardCooldown[$gcOld]).TotalSeconds -gt 300.0) { $GuardCooldown.Remove($gcOld) }
                    }
                }
                if ($script:DefendCooldown.Count -gt 200) {
                    foreach ($dcOld in @($script:DefendCooldown.Keys)) {
                        if (($nowUtc - $script:DefendCooldown[$dcOld]).TotalSeconds -gt 300.0) { $script:DefendCooldown.Remove($dcOld) }
                    }
                }
                if ($PendingGuestCmd.Count -gt 200) {
                    foreach ($pgOld in @($PendingGuestCmd.Keys)) {
                        $pgVal = $PendingGuestCmd[$pgOld]
                        if (-not ($pgVal -is [hashtable]) -or $null -eq $pgVal.ts -or ($nowUtc - $pgVal.ts).TotalSeconds -gt 300.0) {
                            $PendingGuestCmd.Remove($pgOld)
                        }
                    }
                }
                $leftList = @()
                foreach ($k in $RecentPlayers.Keys) {
                    if (-not $curSet.Contains($k)) { $leftList += "$k=$($RecentPlayers[$k])" }
                }
                $recentPlayersText = if ($leftList.Count -gt 0) { ($leftList | Select-Object -First 8) -join '|' } else { "(khong co)" }
                $recentChatText = $null
                Write-BridgeLog "[/AI] $spk ($uin): $q | roster=$roster"
                if ($q -eq "help") {
                    $gLines = Get-RoleGuideLines "auto" $uin
                    foreach ($gl in $gLines) {
                        $sent = Send-YellowRoomChat $gl
                        Write-BridgeLog "[AI->ROOM] ($($sent.result)): $gl"
                        Start-Sleep -Milliseconds 180
                    }
                    continue
                }
                $activeHistList = if (Test-IsOwnerUin $uin) { $OwnerHistory } else { $GuestHistory }
                $histText = if ($activeHistList.Count -gt 0) { ($activeHistList -join "`n") } else { "(khong co)" }
                $qLow = $q.Trim().ToLower()
                $qNorm = (Remove-Diacritics $qLow)
                $plan = $null
                # Fast-path phan quyen Role & Huong dan theo bac quyen
                if ($qNorm -match '^(?:huong\s*dan|hd|cach\s*dung|help|lenh|cac\s*lenh|menu)(?:\s+(?:cho\s+|cua\s+|bac\s+|role\s+)?(khach|guest|thanh\s*vien|tv|member|vip|mod|quan\s*ly|ql|dj|admin|ad|quan\s*tri|qt|chu\s*phong|owner|role|cap\s*role|phan\s*quyen|quyen))?$') {
                    $gTopic = if ($Matches[1]) { $Matches[1].Trim() } else { "auto" }
                    $plan = @{ action = "role_guide"; target = "0"; arg = $gTopic; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:ds|danh\s*sach|list|xem)\s*(?:role|roles|quyen|thanh\s*vien\s*co\s*quyen|admin|mod|vip)$' -or $qNorm -eq 'roles') {
                    $plan = @{ action = "role_list"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:quyen|role)(?:\s+(?:cua\s+)?(.+))?$') {
                    $rWho = if ($Matches[1]) { Strip-TargetFillers $Matches[1].Trim() } else { "" }
                    $plan = @{ action = "role_check"; target = $rWho; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:cap|phan|them|set|gan|cho)\s*(?:role|quyen)\s+(vip|mod|admin|ad|quan\s*tri|qt|quan\s*ly|ql|dj|thanh\s*vien|tv|member)\s+(?:cho\s+)?(.+)$') {
                    $plan = @{ action = "role_set"; target = $Matches[2].Trim(); arg = $Matches[1].Trim(); arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:cap|phan|them|set|gan|cho)\s*(?:role|quyen)\s+(?:cho\s+)?(.+?)\s+(?:lam\s+|len\s+|thanh\s+|la\s+)?(vip|mod|admin|ad|quan\s*tri|qt|quan\s*ly|ql|dj|thanh\s*vien|tv|member)$') {
                    $plan = @{ action = "role_set"; target = $Matches[1].Trim(); arg = $Matches[2].Trim(); arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^cho\s+(.+?)\s+(?:lam|len|quyen|role)\s+(vip|mod|admin|ad|quan\s*tri|qt|quan\s*ly|ql|dj|thanh\s*vien|tv|member)$') {
                    $plan = @{ action = "role_set"; target = $Matches[1].Trim(); arg = $Matches[2].Trim(); arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:xoa|go|thu\s*hoi|huy)\s*(?:het|tat\s*ca|all)\s*(?:role|quyen)$') {
                    $plan = @{ action = "role_clear"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:go|xoa|bo|thu\s*hoi|ha|huy)\s*(?:role|quyen)(?:\s+(?:cua\s+)?)?\s+(.+)$') {
                    $plan = @{ action = "role_del"; target = $Matches[1].Trim(); arg = ""; arg2 = ""; reply = "" }
                } elseif ((Test-IsOwnerUin $uin) -and $q -match '(?i)^(?:thêm|them|cấm|cam)\s*(?:từ\s*cấm|tu\s*cam|từ\s*tục|tu\s*tuc)\s+(.+)$') {
                    $wAdd = $Matches[1].Trim()
                    if ($wAdd.Length -ge 2) {
                        if (-not $script:CustomBadWords.Contains($wAdd)) { $script:CustomBadWords.Add($wAdd); Save-CustomBadWords }
                        Write-BridgeLog "[GUARD-WORD] ADD '$wAdd'"
                        $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Em đã thêm từ cấm '$wAdd' vào bộ lọc cho $(Get-OwnerDisplayName) rồi nha~" }
                    }
                } elseif ((Test-IsOwnerUin $uin) -and $q -match '(?i)^(?:xóa|xoa|bỏ|bo|gỡ|go)\s*(?:từ\s*cấm|tu\s*cam|từ\s*tục|tu\s*tuc)\s+(.+)$') {
                    $wDel = $Matches[1].Trim()
                    $rmOk = $false
                    for ($wi = $script:CustomBadWords.Count - 1; $wi -ge 0; $wi--) {
                        if ($script:CustomBadWords[$wi] -ieq $wDel) { $script:CustomBadWords.RemoveAt($wi); $rmOk = $true }
                    }
                    if ($rmOk) { Save-CustomBadWords; Write-BridgeLog "[GUARD-WORD] DEL '$wDel'" }
                    $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = $(if ($rmOk) { "Em đã gỡ từ cấm '$wDel' cho $(Get-OwnerDisplayName) rồi ạ~" } else { "Không thấy từ '$wDel' trong danh sách từ cấm riêng." }) }
                } elseif ($qNorm -match '^(?:ds|danh\s*sach|xem|list)\s*(?:tu\s*cam|tu\s*tuc)$') {
                    $bwStr = if ($script:CustomBadWords.Count -gt 0) { "Từ cấm riêng ($($script:CustomBadWords.Count)): " + ($script:CustomBadWords -join ", ") } else { "Chưa có từ cấm riêng (bộ lọc mặc định đang bật). Thêm: /AI them tu cam <từ>." }
                    $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = $bwStr }
                } elseif ($qNorm -match '^(?:nao|bo\s*nho|da\s*hoc\s*gi|xem\s*nao|brain)$') {
                    $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = (Get-BrainStatsLine) }
                } elseif ((Test-IsOwnerUin $uin) -and $qNorm -match '^bat\s*(?:tu\s*)?hoc$') {
                    $script:Brain.enabled = $true; $script:BrainDirty = $true; Save-AiBrain $true
                    $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Đã bật tự học chat phòng thành công." }
                } elseif ((Test-IsOwnerUin $uin) -and $qNorm -match '^tat\s*(?:tu\s*)?hoc$') {
                    $script:Brain.enabled = $false; $script:BrainDirty = $true; Save-AiBrain $true
                    $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Đã tắt tự học chat phòng thành công." }
                } elseif ((Test-IsOwnerUin $uin) -and $q -match '(?i)^(?:học|hoc|dạy|day)\s*[:\-]?\s*(.+?)\s*(?:=|=>|->|\blà\b|\bla\b|\bnghĩa\s*là\b|\bnghia\s*la\b)\s*(.+)$') {
                    $okLearn = Add-BrainRule $Matches[1] $Matches[2]
                    $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = $(if ($okLearn) { "Đã học và lưu thành công." } else { "Thiếu nội dung để học." }) }
                } elseif ((Test-IsOwnerUin $uin) -and $q -match '(?i)^(?:nhớ|nho|ghi\s*nhớ|ghi\s*nho)\s*[:\-]?\s*(.+)$') {
                    $factVal = $Matches[1].Trim()
                    $factKey = ($factVal -split '\s+' | Select-Object -First 3) -join ' '
                    $okLearn = Add-BrainRule $factKey $factVal
                    $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = $(if ($okLearn) { "Đã ghi nhớ thành công." } else { "Thiếu nội dung để nhớ." }) }
                } elseif ((Test-IsOwnerUin $uin) -and $q -match '(?i)^(?:quên|quen|xóa\s*nhớ|xoa\s*nho)\s+(.+)$') {
                    $rmCnt = Remove-BrainRule $Matches[1]
                    $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = $(if ($rmCnt -gt 0) { "Đã xóa $rmCnt kiến thức liên quan thành công." } else { "Không tìm thấy mục nào khớp trong bộ nhớ." }) }
                } elseif ($q -match '(?i)(https?://(?:(?:www\.|m\.)?tiktok\.com/(?:@[A-Za-z0-9._]{2,24}(?:/(?:video|photo)/\d+)?|t/\S+)|(?:vt|vm)\.tiktok\.com/\S+))' -and $qNorm -notmatch '\b(?:mo|bat|phat|play)\s+nhac\b') {
                    $plan = @{ action = "check_tiktok"; target = "0"; arg = $Matches[1].Trim(); arg2 = ""; reply = "" }
                } elseif ($q -match '(?i)(https?://(?:www\.)?instagram\.com/(?:(?:p|reel|reels|tv)/[A-Za-z0-9_-]{5,30}|[A-Za-z0-9._]{1,30})/?)') {
                    $plan = @{ action = "check_ig"; target = "0"; arg = $Matches[1].Trim(); arg2 = ""; reply = "" }
                } elseif ($q -match '(?i)(https?://(?:discord\.gg/[A-Za-z0-9-]+|discord(?:app)?\.com/(?:invite/[A-Za-z0-9-]+|users/\d{17,20})))') {
                    $plan = @{ action = "check_discord"; target = "0"; arg = $Matches[1].Trim(); arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:co\s+)?(?:tra|check|kt|kiem\s*tra|soi)\s+(?:duoc\s+)?(?:ig|ins|insta(?:gram)?|dis(?:cord)?|dc|tik\s*tok|tiktok|ttok|mxh)(?:\s+(?:duoc|dc))?\s+(?:khong|ko|kh|k|nhi|a)\??$' -or $qNorm -match '^(?:tra|check|kt|kiem\s*tra|soi)\s+(?:ig|ins|insta(?:gram)?|dis(?:cord)?|dc|tik\s*tok|tiktok|ttok|mxh)\s+(?:duoc|dc)\s*(?:khong|ko|kh|k)?\??$') {
                    $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Có hỗ trợ tra trực tiếp! Dùng: /AI check tiktok <user/link> | /AI tra ig <user/link> | /AI tra dis <ID/user/invite> | /AI soi <tên/UID>." }
                } elseif ($qNorm -match '^(?:tra|check|kt|kiem\s*tra|xem)\s+tiktok([a-z0-9._]{3,24})$') {
                    $plan = @{ action = "check_tiktok"; target = "0"; arg = $Matches[1].Trim(); arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:soi|phan\s*tich|danh\s*gia|check)\s+(ig|ins|insta(?:gram)?|dis(?:cord)?|dc|tik\s*tok|tiktok|ttok)\s+(@?[a-z0-9._-]{2,32}|\d{15,20})\s+(?=.*\b(?:real|fake|clone|that|gia|buff|tuong\s*tac|uy\s*tin|danh\s*gia|phan\s*tich|xem|sao|the\s*nao)\b)(.{3,})$') {
                    $aPlat = if ($Matches[1] -match 'ig|ins|insta') { "ig" } elseif ($Matches[1] -match 'dis|dc') { "discord" } else { "tiktok" }
                    $aTgt = $Matches[2].Trim()
                    $plan = @{ action = "analyze_social"; target = "0"; arg = $aPlat; arg2 = $aTgt; reply = "" }
                } elseif ($qNorm -match '^(?:soi|soi\s*all|check\s*all|tra\s*all|full\s*in4)\s+(.+)$' -and $Matches[1] -notmatch '^(?:ig|ins|insta|dis|discord|dc|tik|tiktok|ttok)\b') {
                    $plan = @{ action = "soi_all"; target = "0"; arg = (Strip-TargetFillers $Matches[1].Trim()); arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:(tra|check|kt|kiem\s*tra|xem|xin|tim|lay|hoi|cho\s*(?:xin|toi|minh|em)?|co)\s+)?(?:(?:thong\s*tin|tt|info|in4|tai\s*khoan|tk|acc|nick|kenh|trang|ho\s*so|id)\s+)?(ig|ins|insta(?:gram)?|dis(?:cord)?|dc|fb|facebook|tik\s*tok|tik|ttok|zalo|tam\s*trang|tieu\s*su|bio|mxh|in4)(?:\s+(?:cua|cho))?(?:\s+(.+?))?(?:\s+(?:la\s*gi|ko|khong|nha|nhe|di|voi))?$') {
                    $pVerb = if ($Matches[1]) { $Matches[1].Trim() } else { "" }
                    $pAsp = $Matches[2].Trim()
                    $pWhoRaw = if ($Matches[3]) { Strip-TargetFillers $Matches[3].Trim() } else { "" }
                    $pRawOrig = if ($Matches[3]) { $Matches[3].Trim() } else { "" }
                    $isLookupVerb = ($pVerb -match '^(?:tra|check|kt|kiem\s*tra|tim|xem)$')
                    $directIg = ""
                    $directDis = ""
                    $directTt = ""
                    if (-not $pRawOrig -and $isLookupVerb -and $pAsp -match '^(?:dis|dc)') {
                        $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Gõ kèm tên/ID Discord cần tra nhé (VD: /AI tra dis minhman20056e4 hoặc /AI tra dis 1133687971560816681 hoặc /AI tra dis discord.gg/...)." }
                    } elseif (-not $pRawOrig -and $isLookupVerb -and $pAsp -match '^(?:ig|ins|insta)') {
                        $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Gõ kèm username hoặc link Instagram cần tra nhé (VD: /AI tra ig jollibee hoặc /AI ig <tên người trong phòng>)." }
                    } elseif (-not $pRawOrig -and $isLookupVerb -and $pAsp -match '^(?:tik|ttok)') {
                        $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Gõ kèm username, ID hoặc link TikTok cần tra nhé (VD: /AI check tiktok datvilla94)." }
                    } else {
                        if ($pAsp -match '^(?:ig|ins|insta)' -and $pRawOrig) {
                            $candIg = ($pRawOrig -replace '^(?:@|https?://(?:www\.)?instagram\.com/)', '').TrimEnd('/', '?', ' ')
                            if ($pRawOrig.StartsWith('@') -or $pRawOrig -match '(?i)instagram\.com/' -or ($isLookupVerb -and $candIg -match '^[A-Za-z0-9._]{2,30}$' -and $candIg -match '[._0-9]')) {
                                $directIg = if ($pRawOrig -match '(?i)instagram\.com/') { $pRawOrig.Trim() } else { $candIg }
                            }
                        } elseif ($pAsp -match '^(?:dis|dc)' -and $pRawOrig) {
                            if ($pRawOrig -match '^\d{17,20}$' -or $pRawOrig.StartsWith('@') -or $pRawOrig -match '(?i)(?:discord\.gg|discord(?:app)?\.com/(?:invite|users))/' -or ($isLookupVerb -and $pRawOrig -match '^[A-Za-z0-9._]{2,32}$' -and $pRawOrig -match '[._0-9]')) {
                                $directDis = $pRawOrig.Trim()
                            }
                        } elseif ($pAsp -match '^(?:tik|ttok)' -and $pRawOrig) {
                            $candTt = ($pRawOrig -replace '^(?:@|https?://(?:www\.|m\.)?tiktok\.com/@?)', '').TrimEnd('/', '?', ' ')
                            $inRosterMatch = ($roster -and $candTt -and $roster.ToLower().Contains($candTt.ToLower()))
                            if ($pRawOrig.StartsWith('@') -or $pRawOrig -match '(?i)tiktok\.com/' -or $candTt -match '^\d{15,20}$' -or ($isLookupVerb -and $candTt -match '^[A-Za-z0-9._]{2,24}$' -and (-not $inRosterMatch) -and ($candTt -notmatch '^\d{5,10}$'))) {
                                $directTt = $pRawOrig.Trim()
                            }
                        }
                        if ($directIg) {
                            $plan = @{ action = "check_ig"; target = "0"; arg = $directIg; arg2 = ""; reply = "" }
                        } elseif ($directDis) {
                            $plan = @{ action = "check_discord"; target = "0"; arg = $directDis; arg2 = ""; reply = "" }
                        } elseif ($directTt) {
                            $plan = @{ action = "check_tiktok"; target = "0"; arg = $directTt; arg2 = ""; reply = "" }
                        } else {
                            $pUid = if (-not $pWhoRaw -or $pWhoRaw -match '^(?:la\s*gi|ko|khong)$') { $uin }
                                elseif ($pWhoRaw -match '^(?:toi|self|t|em)$') { $uin }
                                elseif ($pWhoRaw -eq 'minh' -and $pRawOrig -match 'mình') { $uin }
                                elseif ($pWhoRaw -match '^(?:minh|a\s*minh|anh\s*minh|chu\s*phong|host|minhhh&?)$') { Get-ActiveOwnerUin }
                                else { Resolve-TargetUid $pWhoRaw $roster $RecentPlayers }
                            if ($pUid) {
                                $ansField = Answer-ProfileFieldQuestion $pUid $pAsp
                                # Neu tra theo ten nguoi trong phong nhung ho so MW khong ghi MXH, tu dong thu tra thang tren nen tang do
                                if ($ansField -and $isLookupVerb -and $pRawOrig -match '^[A-Za-z0-9._]{2,30}$' -and ($ansField -match 'không ghi (?:TikTok|IG|Discord|tâm trạng)')) {
                                    if ($pAsp -match '^(?:tik|ttok)') { $plan = @{ action = "check_tiktok"; target = "0"; arg = $pRawOrig.Trim(); arg2 = ""; reply = "" } }
                                    elseif ($pAsp -match '^(?:ig|ins|insta)') { $plan = @{ action = "check_ig"; target = "0"; arg = $pRawOrig.Trim(); arg2 = ""; reply = "" } }
                                    elseif ($pAsp -match '^(?:dis|dc)') { $plan = @{ action = "check_discord"; target = "0"; arg = $pRawOrig.Trim(); arg2 = ""; reply = "" } }
                                }
                                if ((-not $plan) -and $ansField) { $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = $ansField } }
                            } elseif ($pAsp -match '^(?:ig|ins|insta)' -and $pRawOrig) {
                                $candIg = ($pRawOrig -replace '\s+', '').TrimStart('@').TrimEnd('/')
                                if ($candIg -match '^[A-Za-z0-9._]{2,30}$') {
                                    $plan = @{ action = "check_ig"; target = "0"; arg = $candIg; arg2 = ""; reply = "" }
                                }
                            } elseif ($pAsp -match '^(?:dis|dc)' -and $pRawOrig) {
                                $candDis = ($pRawOrig -replace '\s+', '').Trim()
                                if ($candDis -match '^(?:@?[A-Za-z0-9._]{2,32}|\d{17,20})$') {
                                    $plan = @{ action = "check_discord"; target = "0"; arg = $candDis; arg2 = ""; reply = "" }
                                }
                            } elseif ($pAsp -match '^(?:tik|ttok)' -and $pRawOrig) {
                                $candTt = ($pRawOrig -replace '\s+', '').TrimStart('@').TrimEnd('/')
                                if ($candTt -match '^[A-Za-z0-9._]{2,24}$' -or $pRawOrig -match '(?i)tiktok\.com/') {
                                    $plan = @{ action = "check_tiktok"; target = "0"; arg = $pRawOrig.Trim(); arg2 = ""; reply = "" }
                                }
                            }
                        }
                    }
                }
                if ($null -eq $plan) {
                if ($qNorm -match '^(?:tat|dung|stop)\s*(?:bao\s*dinh\s*ky|cap\s*nhat\s*bang|de\s*bang)$') {
                    $script:AiChatBoardAutoOn = $false
                    $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Em tạm tắt tự gửi bảng trạng thái định kỳ 22s (tin chat và báo mic mới vẫn đổ trực tiếp lên chat phòng nha $(Get-OwnerDisplayName)~)." }
                } elseif ($qNorm -match '^(?:bat|mo)\s*(?:bao\s*dinh\s*ky|cap\s*nhat\s*bang|de\s*bang)$') {
                    $script:AiChatBoardAutoOn = $true
                    $script:AiChatBoardLastPushUtc = [DateTime]::MinValue
                    $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Hai~ Em bật lại tự đè bảng trạng thái loa & chat lên khung chat mỗi 22s rồi nha~" }
                } elseif ($q.Trim() -match '(?i)^\??(?:chatma|no1001|chatno1001|ghostchat)(?:\s+([\s\S]+))?$') {
                    $cmArgs = if ($Matches[1]) { $Matches[1].Trim() } else { "" }
                    $plan = @{ action = "chatma"; target = "0"; arg = $cmArgs; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^\??(?:tat|dung|stop|ngat|ngung|huy)\s*(?:all|het|tat\s*ca|toan\s*bo|ket\s*noi|noi\s*(?:het|all|tat\s*ca|ca\s*2|ca\s*hai|full)|ca\s*2|ca\s*hai|full|ca\s*mic\s*(?:ca|va|voi|\+)\s*chat|ca\s*chat\s*(?:ca|va|voi|\+)\s*mic|mic\s*(?:va|voi|\+|ca)\s*chat|chat\s*(?:va|voi|\+|ca)\s*mic)(?:\s+(?:di|nha|nhe|voi))?$' -or $qNorm -match '^\??(?:tatall|tathet|stopall|ngathet)$') {
                    $plan = @{ action = "botmic_stop"; target = "0"; arg = "both"; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^\??(?:tat|dung|stop|ngat|ngung|huy|bo|xoa)\s*\??(?:noi\s*(?:2\s*(?:doan\s*)?)?chat|chat\s*2\s*chieu|cau\s*chat|ghep\s*chat|noichat|chatbridge)(?:\s+(\d{4,12}))?$' -or $qNorm -match '^\??(?:noichatstop|tatnoichat|stopnoichat|chatbridgestop)$') {
                    $cbStopTgt = if ($Matches.ContainsKey(1) -and $Matches[1]) { $Matches[1].Trim() } else { "" }
                    $plan = @{ action = "chat_bridge_stop"; target = "0"; arg = $cbStopTgt; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^\??(?:tat|dung|stop|ngat|ngung|huy|bo|xoa)\s*\??(?:lien\s*thong(?:\s*chat)?|chat(?:\s*lien\s*thong|\s*chung|\s*phong\s*kia)?)(?:\s+(\d{4,12}))?$' -and ([MwAiChatHub]::CountAlive() -gt 0 -or [MwAiChatWatchRunner]::IsAlive())) {
                    $cbStopTgt2 = if ($Matches.ContainsKey(1) -and $Matches[1]) { $Matches[1].Trim() } else { "" }
                    if ([MwAiChatHub]::CountAlive() -gt 0) {
                        $plan = @{ action = "chat_bridge_stop"; target = "0"; arg = $cbStopTgt2; arg2 = ""; reply = "" }
                    } else {
                        $plan = @{ action = "botchat_stop"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                    }
                } elseif ($qNorm -match '^\??(?:them|add)\s*\??(?:noi\s*(?:2\s*)?chat|noichat|chatbridge)\s+(.+)$' -or $qNorm -match '^\??(?:noi\s*(?:2\s*)?chat|noichat|chatbridge)\s+(?:them|add)\s+(.+)$' -or $qNorm -match '^\??noi\s+(?:them|add)\s+chat\s+(.+)$') {
                    $plan = @{ action = "chat_bridge_start"; target = "0"; arg = $Matches[1].Trim(); arg2 = "add"; reply = "" }
                } elseif ($qNorm -match '^\??(?:trang\s*thai\s*)?(?:noi\s*(?:2\s*)?chat|chat\s*2\s*chieu|noichat|chatbridge)\s*(?:status|trang\s*thai|check|kiem\s*tra)$' -or $qNorm -match '^trang\s*thai\s*(?:noi\s*chat|chat\s*2\s*chieu|noichat)$') {
                    $plan = @{ action = "chat_bridge_status"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^\??(?:tat|dung|stop|ngat|ngung|huy|bo|xoa)\s*\??(?:noi\s*(?:2\s*(?:ben\s*)?)?mic|mic\s*2\s*chieu|cau\s*mic|ghep\s*mic|noi\s*thoai|noimic|micbridge|chi\s*nghe|nghe\s*rieng|nghe\s*1\s*chieu|nghe\s*mot\s*chieu|nghe\s*loa\s*may|nghe\s*tai\s*nghe|nghe\s*phong|nghe|noi\s*(?:\d*\s*map|\d+\s*phong|het(?:\s*\d*\s*(?:map|phong))?|ca\s*\d+\s*(?:map|phong)|cung\s*luc(?:\s*(?:het|ca))?(?:\s*\d*\s*(?:map|phong))?|1\s*chieu|mot\s*chieu)|noi(?=$|\s+\d{4,12}$)|noi4map|loa\s*tong|loatong|phat\s*mic|phatmic|phat\s*loa(?:\s*tong)?)(?:\s+(\d{4,12}))?$' -or $qNorm -match '^\??(?:noimicstop|tatnoimic|stopnoimic|micbridgestop|tatnghe|nghestop|tatnoi|noistop|tatloatong|loatongstop|tatphatmic|phatmicstop)$') {
                    $mbStopTgt = if ($Matches.ContainsKey(1) -and $Matches[1]) { $Matches[1].Trim() } else { "" }
                    $plan = @{ action = "mic_bridge_stop"; target = "0"; arg = $mbStopTgt; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^\??(?:trang\s*thai\s*)?(?:noi\s*(?:2\s*)?mic|mic\s*2\s*chieu|noimic|micbridge|loa\s*tong|loatong|phat\s*mic|phatmic|noi\s*4\s*map|noi4map|chi\s*nghe|nghe\s*1\s*chieu)\s*(?:status|trang\s*thai|check|kiem\s*tra)$' -or $qNorm -match '^trang\s*thai\s*(?:noi\s*mic|mic\s*2\s*chieu|noimic|loa\s*tong|loatong|phat\s*mic|noi\s*4\s*map|chi\s*nghe)$') {
                    $plan = @{ action = "mic_bridge_status"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^\??(?:them|add)\s*\??(?:noi\s*(?:\d+\s*(?:map|phong)|het|1\s*chieu)|loa\s*tong|loatong|phat\s*mic|phatmic|phat\s*loa|noi)\s+(.+)$' -and $Matches[1] -notmatch '^(?:chat|mic|chuyen|phong|nhac)\b') {
                    $plan = @{ action = "mic_speak_only"; target = "0"; arg = $Matches[1].Trim(); arg2 = "add"; reply = "" }
                } elseif ($qNorm -match '^\??(?:loa\s*tong|loatong|phat\s*mic|phatmic|phat\s*loa|noi\s*\d+\s*(?:map|phong)|noi)\s+(?:them|add)\s+(.+)$' -and $Matches[1] -notmatch '^(?:chat|mic|chuyen|phong|nhac)\b') {
                    $plan = @{ action = "mic_speak_only"; target = "0"; arg = $Matches[1].Trim(); arg2 = "add"; reply = "" }
                } elseif ($qNorm -match '(?:qu(?:ye|e)t\s*phong|tim\s*phong|san\s*phong|loc\s*phong).*(?:noi\s*chat|noichat|noi\s*mic|noimic|noi\s*(?:ca\s*2|ca\s*hai|full)|nghe\s*1\s*chieu|chi\s*nghe|loa\s*tong|noi\s*1\s*chieu|noi\s*thoai)' -or $qNorm -match '^\??(?:(?:bat|mo)\s+)?(?:noi\s*(?:chat|mic|ca\s*2|ca\s*hai|full|1\s*chieu)|noichat|noimic|nghe\s*1\s*chieu|chi\s*nghe|loa\s*tong|loatong)\s+(?:(?:\d+\s+)?(?:phong|map)\s+(?:dong(?:\s*nguoi|\s*nhat)?|co\s*nguoi|san\s*nguoi|ngau\s*nhien|random|hat|karaoke|tro\s*chuyen|tam\s*su|chill|dam\s*cuoi|cuoi|tim\s*ny|to\s*tinh|ny)|(?:dong\s+(?:nguoi|nhat)|co\s*nguoi|san\s*nguoi|ngau\s*nhien|random)\b)' -or $qNorm -match '^\??(?:(?:bat|mo)\s+)?noi\s+[2-4]\s+(?:phong|map)\s+(?:dong(?:\s*nguoi|\s*nhat)?|co\s*nguoi|san\s*nguoi|ngau\s*nhien|random|hat|karaoke|tro\s*chuyen|tam\s*su|chill|dam\s*cuoi|cuoi|tim\s*ny|to\s*tinh|ny)\b') {
                    $fcMap = "both"
                    if ($qNorm -match '\b(dam\s*cuoi|cuoi|ket\s*hon)\b') { $fcMap = "cuoi" }
                    elseif ($qNorm -match '\b(tim\s*ny|kiem\s*ny|to\s*tinh|hen\s*ho|ny)\b') { $fcMap = "timny" }
                    elseif ($qNorm -match '\b(hat|karaoke)\b') { $fcMap = "hat" }
                    elseif ($qNorm -match '\b(tro\s*chuyen|tam\s*su|chill)\b') { $fcMap = "chat" }
                    elseif ($qNorm -match '\b(\d{10,18})\b') { $fcMap = $Matches[1] }
                    $fcKind = "both"
                    if ($qNorm -match '(?:noi\s*(?:ca\s*2|ca\s*hai|full)|mic\s*(?:va|voi|\+|&)\s*chat|chat\s*(?:va|voi|\+|&)\s*mic)') { $fcKind = "both" }
                    elseif ($qNorm -match '(?:nghe\s*1\s*chieu|chi\s*nghe)') { $fcKind = "mic_listen" }
                    elseif ($qNorm -match '(?:loa\s*tong|loatong|noi\s*1\s*chieu)|^\??(?:(?:bat|mo)\s+)?noi\s+[2-4]\s+(?:phong|map)\b') { $fcKind = "mic_speak" }
                    elseif ($qNorm -match '(?:noi\s*chat|noichat)') { $fcKind = "chat" }
                    elseif ($qNorm -match '(?:noi\s*mic|noimic|noi\s*thoai)') { $fcKind = "mic" }
                    $fcCnt = 1
                    if ($qNorm -match '(?<!\bca\s+)\b([2-4])\s*(?:phong|map)\b' -or $qNorm -match '(?:chat|mic|full|tong|chieu)\s+([2-4])\b') { $fcCnt = [int]$Matches[1] }
                    $plan = @{ action = "find_connect_busy"; target = "0"; arg = "$fcMap|$fcKind|$fcCnt"; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^\??(?:(?:bat|mo|lam(?:\s+cai)?|chay)\s+)?\??(?:noi\s*(?:cung\s*luc(?:\s+(?:het|ca|toan\s*bo))?(?:\s+\d+\s*(?:map|phong))?|het(?:\s+(?:ca\s*)?\d*\s*(?:map|phong))?|ca\s*\d+\s*(?:map|phong)|toan\s*bo(?:\s+\d*\s*(?:map|phong))?|tat\s*ca(?:\s+\d*\s*(?:map|phong))?|\d+\s*(?:map|phong)|1\s*chieu|mot\s*chieu|sang)|noi4map|loa\s*tong|loatong|phat\s*mic(?:\s+(?:het|ca|cung\s*luc|\d+\s*(?:map|phong)))?|phatmic|phat\s*loa(?:\s+(?:tong|het|ca|\d+\s*(?:map|phong)))?)(?:\s+(.+))?$') {
                    $spRaw = if ($Matches[1]) { $Matches[1].Trim() } else { "" }
                    $spFlag = if ($qNorm -match '(?:4\s*(?:map|phong)|het\s*4|ca\s*4|toan\s*bo|tat\s*ca|noi4map)') { "autofill4" } else { "" }
                    $plan = @{ action = "mic_speak_only"; target = "0"; arg = $spRaw; arg2 = $spFlag; reply = "" }
                } elseif ($qNorm -match '^\??(?:(?:bat|mo|lam(?:\s+cai)?|chay)\s+)?\??(?:(?:chi\s+)?nghe\s*(?:rieng|loa\s*may|tai\s*nghe|len))(?:\s+(.+))?$') {
                    $lpRaw = if ($Matches[1]) { $Matches[1].Trim() } else { "" }
                    $plan = @{ action = "mic_listen_private"; target = "0"; arg = $lpRaw; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^\??(?:them|add)\s*\??(?:chi\s*nghe|nghe\s*1\s*chieu|nghe\s*phong|nghe)\s+(.+)$' -and $Matches[1] -notmatch '^(?:nhac|bai|chat|mic|loa)\b') {
                    $plan = @{ action = "mic_listen_only"; target = "0"; arg = $Matches[1].Trim(); arg2 = "add"; reply = "" }
                } elseif ($qNorm -match '^\??(?:(?:bat|mo|lam(?:\s+cai)?|chay)\s+)?\??(?:chi\s*nghe|nghe\s*1\s*chieu|nghe\s*mot\s*chieu|nghe\s*(?:khong|ko|kh)\s*noi\s*mic|nghe\s*phong)(?:\s+(.+))?$') {
                    $loRaw = if ($Matches[1]) { $Matches[1].Trim() } else { "" }
                    $plan = @{ action = "mic_listen_only"; target = "0"; arg = $loRaw; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^\??nghe(?:\s+(.+))?$' -and ((-not $Matches[1]) -or $Matches[1] -notmatch '^(?:nhac|bai|chat|mic|loa|khong|ko|duoc|dc|gi|sao|ro|be|to|em|on)\b')) {
                    $loRaw2 = if ($Matches[1]) { $Matches[1].Trim() } else { "" }
                    if (-not $loRaw2 -or $loRaw2 -match '^(?:them|add|\d{4,12}|map|phong|toi|den)') {
                        $plan = @{ action = "mic_listen_only"; target = "0"; arg = $loRaw2; arg2 = ""; reply = "" }
                    }
                } elseif ($qNorm -match '^\??(?:them|add)\s*\??(?:noi\s*(?:2\s*)?mic|noimic|micbridge)\s+(.+)$' -or $qNorm -match '^\??(?:noi\s*(?:2\s*)?mic|noimic|micbridge)\s+(?:them|add)\s+(.+)$' -or $qNorm -match '^\??noi\s+(?:them|add)\s+mic\s+(.+)$') {
                    $plan = @{ action = "mic_bridge_start"; target = "0"; arg = $Matches[1].Trim(); arg2 = "add"; reply = "" }
                } elseif ($qNorm -match '^\??(?:(?:bat|mo|lam(?:\s+cai)?|chay)\s+)?\??(?:noi\s*(?:ca\s*2|ca\s*hai|full|ca\s*mic\s*(?:(?:ca|va|voi|\+|&)\s*)?chat|ca\s*chat\s*(?:(?:ca|va|voi|\+|&)\s*)?mic|mic\s*(?:(?:va|voi|\+|ca|&)\s*)?chat|chat\s*(?:(?:va|voi|\+|ca|&)\s*)?mic|2\s*ben\s*full)|noichatmic|noimicchat)(?:\s+(.+))?$') {
                    $mcRaw = if ($Matches[1]) { $Matches[1].Trim() } else { "" }
                    $plan = @{ action = "mic_chat_bridge_start"; target = "0"; arg = $mcRaw; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^\??(?:(?:bat|mo|lam(?:\s+cai)?|chay)\s+)?\??(?:noi\s*(?:2\s*(?:ben\s*|chieu\s*)?)?mic|mic\s*2\s*chieu|cau\s*mic|ghep\s*mic|noi\s*thoai|noimic|micbridge)(?:\s+(.+))?$') {
                    $mbRaw = if ($Matches[1]) { $Matches[1].Trim() } else { "" }
                    $plan = @{ action = "mic_bridge_start"; target = "0"; arg = $mbRaw; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^\??(?:(?:bat|mo|lam(?:\s+cai)?|chay)\s+)?\??(?:noi\s*(?:2\s*(?:doan\s*|ben\s*)?)?chat|chat\s*2\s*chieu|cau\s*chat|ghep\s*chat|noichat|chatbridge)(?:\s+(.+))?$') {
                    $cbRaw = if ($Matches[1]) { $Matches[1].Trim() } else { "" }
                    $plan = @{ action = "chat_bridge_start"; target = "0"; arg = $cbRaw; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:bat|mo|on)\s+(?:anti\s*mic|chong\s*mic|chong\s*nghe\s*len|antibotmic)$' -or $qNorm -match '^(?:anti\s*mic|chong\s*mic|antibotmic)\s+on$') {
                    $plan = @{ action = "antimic_on"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:tat|ngat|dung|off)\s+(?:anti\s*mic|chong\s*mic|chong\s*nghe\s*len|antibotmic)$' -or $qNorm -match '^(?:anti\s*mic|chong\s*mic|antibotmic)\s+off$') {
                    $plan = @{ action = "antimic_off"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:(?:trang\s*thai|check|xem)\s+)?(?:anti\s*mic|chong\s*mic|chong\s*nghe\s*len|antibotmic)$') {
                    $plan = @{ action = "antimic_status"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:tat|dung|stop|ngat|ngung|huy)\s*(?:ket\s*noi|noi\s*phong|theo\s*doi\s*phong|noi\s*(?:ca\s*2|ca\s*hai|full)|ca\s*2|ca\s*hai|full|ca\s*mic\s*(?:ca|va|voi|\+)\s*chat|ca\s*chat\s*(?:ca|va|voi|\+)\s*mic|mic\s*(?:va|voi|\+|ca)\s*chat|chat\s*(?:va|voi|\+|ca)\s*mic)$') {
                    $plan = @{ action = "botmic_stop"; target = "0"; arg = "both"; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:qu(?:ye|e)t\s*phong|tim\s*phong|san\s*phong|xem\s*phong(?:\s*dong|\s*co\s*nguoi|\s*dang\s*mo)?|phong\s*(?:dong(?:\s*nguoi|\s*nhat)?|co\s*nguoi|san\s*nguoi|dang\s*mo))(?:\s+(.+))?$') {
                    $scMap = "both"
                    if ($qNorm -match '\b(dam\s*cuoi|cuoi|ket\s*hon)\b') { $scMap = "cuoi" }
                    elseif ($qNorm -match '\b(tim\s*ny|kiem\s*ny|to\s*tinh|hen\s*ho|ny)\b') { $scMap = "timny" }
                    elseif ($qNorm -match '\b(hat|karaoke)\b') { $scMap = "hat" }
                    elseif ($qNorm -match '\b(tro\s*chuyen|tam\s*su|chill|chat)\b') { $scMap = "chat" }
                    elseif ($qNorm -match '\b(\d{10,18})\b') { $scMap = $Matches[1] }
                    $scFilter = "dong"
                    if ($qNorm -match '\b(cloud|may\s*chu)\b') { $scFilter = "cloud" }
                    elseif ($qNorm -match '\b(con\s*cho|chua\s*day|slot|vao\s*duoc)\b') { $scFilter = "con cho" }
                    elseif ($qNorm -match '\b(khoa|co\s*mk)\b') { $scFilter = "khoa" }
                    elseif ($qNorm -match '\b(tat\s*ca|all)\b') { $scFilter = "" }
                    $plan = @{ action = "scan_rooms"; target = "0"; arg = $scMap; arg2 = $scFilter; reply = "" }
                } elseif ($qNorm -match '^\??(?:(?:ket\s*noi|noi|vao|nghe|bat|botmic(?:\s*de)?|bot\s*mic(?:\s*de)?|botchat(?:\s*de)?|doc\s*chat|xem\s*chat)(?:\s+(?:vao|toi|den))?\s+)?(?:phong\s+(?:(?:hat|karaoke|tro\s*chuyen|tam\s*su|chill|chat|dam\s*cuoi|cuoi|tim\s*ny)\s+)?(?:dong\s+(?:nhat|nguoi)|full(?:\s*slot)?|day\s+(?:slot|nguoi))|(?:phong\s+)?(?:full\s*slot|day\s*slot|day\s*nguoi|phong\s+full))(?:\s+(?:hat|karaoke|tro\s*chuyen|tam\s*su|chill|chat|dam\s*cuoi|cuoi|tim\s*ny))?[\s''".,!?]*$') {
                    $cfMode = "both"
                    if ($qNorm -match '\b(hat|karaoke)\b') { $cfMode = "hat" }
                    elseif ($qNorm -match '\b(tro\s*chuyen|tam\s*su|chill)\b') { $cfMode = "chat" }
                    $plan = @{ action = "connect_full_room"; target = "0"; arg = $cfMode; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:ket\s*noi|noi\s*phong|noi\s*loa|ghep\s*phong|lien\s*ket)(?:\s+(?:voi|den|toi|vao))?(?:\s+phong)?\s+(.+)$') {
                    $knRest = ($Matches[1] -replace '\s+(?:duoc\s*khong|dc\s*khong|dc\s*ko|di|nha|nhe|voi)\s*\??$', '').Trim().Trim("'", '"', '.', ',', '!', '?')
                    $knParts = @($knRest -split '\s+')
                    $knClean = @($knParts | Where-Object { $_ -notin @("de","mic","chat","va","voi","+") })
                    $knTgt = if ($knClean.Count -ge 1) { $knClean[0] } else { "" }
                    $knSpoof = if ($knClean.Count -ge 2) { $knClean[1] } else { "" }
                    if ($knTgt) {
                        $plan = @{ action = "botmic_de"; target = "0"; arg = $knTgt; arg2 = $knSpoof; reply = "de" }
                    }
                } elseif ($qNorm -match '^\??(?:tat|dung|stop|ngung|huy|thoat)\s*\??(?:botchat|bot\s*chat|botchatde|bot\s*doc\s*chat|doc\s*chat|xem\s*chat|xemchat|nghe\s*chat)(?:\s+de)?$' -or $qNorm -match '^\??(?:botchatstop|tatxemchat|stopchat|stopxemchat|docchatstop)$') {
                    $plan = @{ action = "botchat_stop"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^\??(?:(?:bat|dung|mo|vao|thu|test|keu|goi|chay)\s+)?\??(?:botchat\s*de|bot\s*chat\s*de|botchatde|xemchat\s*de|xemchatde|docchat\s*de|docchatde|doc\s*chat\s*de|bot\s*doc\s*chat(?:\s*de)?|botchat|bot\s*chat|xemchat|xem\s*chat|docchat|doc\s*chat|nghe\s*chat)(?:\s+(.+))?$') {
                    $bcRest = if ($Matches[1]) { ($Matches[1] -replace '\s+(?:duoc\s*khong|dc\s*khong|dc\s*ko|ko|khong|di|nha|nhe|voi)\s*\??$', '').Trim() } else { "" }
                    $bcRest = ($bcRest -replace '^(?:vao\s+)(?:phong\s+)?', '' -replace '^phong\s+', '').Trim()
                    if (-not $bcRest -or $bcRest -match '^(?:vao|nay|phong\s*nay|hien\s*tai|here)$') {
                        if ((-not $bcRest) -and [MwAiChatWatchRunner]::IsAlive()) {
                            $upS = [MwAiChatWatchRunner]::UptimeSec()
                            $mCnt = [MwAiChatWatchRunner]::GetMsgCount()
                            $rec = [MwAiChatWatchRunner]::GetRecent()
                            $tailTxt = ""
                            if ($rec -and $rec.Count -gt 0) {
                                try {
                                    $lj = $rec[$rec.Count - 1] | ConvertFrom-Json
                                    $tailTxt = " | Mới nhất: $($lj.speaker): $($lj.content)"
                                } catch {}
                            }
                            $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Hai~ Bot đọc chat đang bám phòng $($script:AiChatResolvedOwner) (${upS}s, $mCnt tin)$tailTxt. Gõ /AI tat botchat để tắt." }
                        } else {
                            $plan = @{ action = "botchat_de"; target = "0"; arg = "here"; arg2 = ""; reply = "de" }
                        }
                    } else {
                        $bcParts = @($bcRest -split '\s+')
                        $allowSp = ($bcParts -contains "spawn" -or $bcParts -contains "full")
                        $cleanBc = @($bcParts | Where-Object { $_ -notin @("de","spawn","full") })
                        $bcTgt = if ($cleanBc.Count -ge 1) { $cleanBc[0] } else { "here" }
                        $bcSpoof = if ($cleanBc.Count -ge 2) { $cleanBc[1] } else { "" }
                        $modeFlag = if ($allowSp) { "spawn" } else { "de" }
                        $plan = @{ action = "botchat_de"; target = "0"; arg = $bcTgt; arg2 = $bcSpoof; reply = $modeFlag }
                    }
                } elseif ($qNorm -match '^\??(?:tat|dung|stop|ngung|huy|thoat)\s*\??(?:botmic|bot\s*mic|botmicde|bot\s*mic\s*de|nghe\s*mic|nghe\s*loa)(?:\s+de)?$' -or $qNorm -match '^\??(?:botmicstop|botmicdestop|micstop|stopbotmic)$') {
                    $plan = @{ action = "botmic_stop"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^\??(?:(?:bat|dung|mo|vao|thu|test|keu|goi|chay)\s+)?\??(?:botmic\s*de|bot\s*mic\s*de|botmicde|de\s*botmic|nghe\s*mic\s*de|nghe\s*loa\s*de|mic\s*de)(?:\s+(.+))?$') {
                    $bmRest = if ($Matches[1]) { ($Matches[1] -replace '\s+(?:duoc\s*khong|dc\s*khong|dc\s*ko|ko|khong|di|nha|nhe|voi)\s*\??$', '').Trim() } else { "" }
                    $bmRest = ($bmRest -replace '^(?:vao\s+)(?:phong\s+)?', '' -replace '^phong\s+', '').Trim()
                    if (-not $bmRest -or $bmRest -match '^(?:vao|nay|phong\s*nay|hien\s*tai|here)$') {
                        if ((-not $bmRest) -and [MwAiVoiceRunner]::IsAlive()) {
                            $null = Show-AiBotmicDetailCard $RecentPlayers
                            $upS = [MwAiVoiceRunner]::UptimeSec()
                            $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Hai~ Em đã cập nhật bảng chi tiết loa + mic + chat phòng $([MwAiVoiceRunner]::GetOwner()) (${upS}s) lên khung chat phòng rồi nha~" }
                        } else {
                            $plan = @{ action = "botmic_de"; target = "0"; arg = "here"; arg2 = ""; reply = "de" }
                        }
                    } else {
                        $bmParts = @($bmRest -split '\s+')
                        $bmTgt = $bmParts[0]
                        $bmSpoof = if ($bmParts.Count -ge 2) { $bmParts[1] } else { "" }
                        $plan = @{ action = "botmic_de"; target = "0"; arg = $bmTgt; arg2 = $bmSpoof; reply = "de" }
                    }
                } elseif ($qNorm -match '^\??(?:(?:bat|mo|vao)\s+)?\??(?:botmic|nghe\s*mic|nghe\s*loa)(?:\s+(.+))?$') {
                    $bmRest = if ($Matches[1]) { ($Matches[1] -replace '\s+(?:duoc\s*khong|dc\s*khong|dc\s*ko|di|nha|nhe)\s*\??$', '').Trim() } else { "" }
                    $bmRest = ($bmRest -replace '^(?:vao\s+)(?:phong\s+)?', '' -replace '^phong\s+', '').Trim()
                    if (-not $bmRest) {
                        if ([MwAiVoiceRunner]::IsAlive()) {
                            $null = Show-AiBotmicDetailCard $RecentPlayers
                            $upS = [MwAiVoiceRunner]::UptimeSec()
                            $mTag = if ([MwAiVoiceRunner]::GetIsDe()) { "?botmicde (đè UID $([MwAiVoiceRunner]::GetSpoof()))" } else { "?botmic (UID $([MwAiVoiceRunner]::GetSpoof()))" }
                            $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Hai~ Em đã hiện lại bảng chi tiết $mTag phòng $([MwAiVoiceRunner]::GetOwner()) (${upS}s) ngay trên khung chat phòng rồi nha~" }
                        } else {
                            $plan = @{ action = "botmic_de"; target = "0"; arg = "here"; arg2 = ""; reply = "normal" }
                        }
                    } else {
                        $bmParts = @($bmRest -split '\s+')
                        $isDeFlag = ($bmParts -contains "de")
                        $cleanParts = @($bmParts | Where-Object { $_ -ne "de" })
                        $bmTgt = if ($cleanParts.Count -ge 1) { $cleanParts[0] } else { "here" }
                        $bmSpoof = if ($cleanParts.Count -ge 2) { $cleanParts[1] } else { "" }
                        $plan = @{ action = "botmic_de"; target = "0"; arg = $bmTgt; arg2 = $bmSpoof; reply = "de" }
                    }
                } elseif ($qNorm -match '^(?:(?:check|kt|kiem\s*tra|xem|quet|scan|tim|ds|danh\s*sach|list|co)\s+)?(?:cac\s+)?phong(?:\s+(?:hien\s*tai\s*)?dang\s*mo|\s+dang\s*mo|\s+hien\s*tai|\s+nao\s*(?:dang\s*)?mo|\s+hat|\s+chat|\s+tro\s*chuyen|\s+dam\s*cuoi|\s+cuoi|\s+tim\s*ny|\s+to\s*tinh|\s+cloud|\s+con\s*cho|\s+khong\s*khoa)(?:\s+(.+))?$' -or $qNorm -match '^(?:quet\s*phong|phongdangmo|dangmo|scan\s*rooms?)(?:\s+(.+))?$') {
                    $sRest = if ($Matches[1]) { $Matches[1].Trim() } else { "" }
                    $sMode = "both"
                    $sFlt  = ""
                    if ($qNorm -match '\b(dam\s*cuoi|cuoi|ket\s*hon)\b') { $sMode = "cuoi" }
                    elseif ($qNorm -match '\b(tim\s*ny|kiem\s*ny|to\s*tinh|hen\s*ho|\bny\b)\b') { $sMode = "ny" }
                    elseif ($qNorm -match '\b(hat|karaoke)\b') { $sMode = "hat" }
                    elseif ($qNorm -match '\b(tro\s*chuyen|tam\s*su|chill)\b' -or ($qNorm -match '\bchat\b' -and $qNorm -notmatch '\bkhoa\s*chat\b')) { $sMode = "chat" }
                    if ($qNorm -match '\b(con\s*cho|chua\s*day|vao\s*duoc)\b') { $sFlt = "con cho" }
                    elseif ($qNorm -match '\b(khong\s*khoa|ko\s*khoa|open)\b') { $sFlt = "mo" }
                    elseif ($qNorm -match '\b(co\s*mk|locked)\b') { $sFlt = "khoa" }
                    elseif ($qNorm -match '\bcloud\b') { $sFlt = "cloud" }
                    if ($sRest) {
                        if ($sRest -match '^\d{10,18}$') { $sMode = $sRest }
                        elseif ($sRest -match '^(?:dam\s*cuoi|cuoi|ket\s*hon)$') { $sMode = "cuoi" }
                        elseif ($sRest -match '^(?:tim\s*ny|kiem\s*ny|to\s*tinh|hen\s*ho|ny)$') { $sMode = "ny" }
                        elseif ($sRest -match '^(?:hat|chat|tro\s*chuyen|both|all|cloud|con\s*cho|khong\s*khoa|ko\s*khoa|mo|khoa)$') {
                            if ($sRest -in @("hat","chat","tro chuyen")) { $sMode = $sRest }
                            elseif ($sRest -notin @("both","all")) { $sFlt = $sRest }
                        } else {
                            $sFlt = $sRest
                        }
                    }
                    $plan = @{ action = "scan_rooms"; target = "0"; arg = $sMode; arg2 = $sFlt; reply = "" }
                } elseif ($qNorm -match '^(?:tra|tim|search|google|gg|wiki|tin\s*tuc)\s+(.+)$') {
                    $plan = @{ action = "web_search"; target = "0"; arg = $Matches[1].Trim(); arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:thoi\s*tiet|nhiet\s*do)\s+(.+)$' -and $Matches[1] -notmatch '^(?:mua|nang|tuyet|dep|toi|sang)$') {
                    $plan = @{ action = "web_search"; target = "0"; arg = $q.Trim(); arg2 = ""; reply = "" }
                } elseif ($qNorm -match '\b(gia\s*vang|ty\s*gia|ti\s*gia|gia\s*usd|gia\s*btc|bitcoin|xo\s*so|ti\s*so|ket\s*qua\s*bong\s*da|hom\s*nay\s*(?:co\s*gi|bao\s*nhieu|la\s*ngay))\b') {
                    $plan = @{ action = "web_search"; target = "0"; arg = $q.Trim(); arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:(?:tra|check|kt|kiem\s*tra|xem|hoi|tim|lay)\s+)?(?:ten|nick|nickname|name)(?:\s+(?:cua|id|uid|acc|nick))*\s+(\d{5,12})\b' -or $qNorm -match '^(?:(?:tra|check|kt|kiem\s*tra|xem|hoi)\s+)?(?:(?:id|uid|acc)\s+)?(\d{5,12})\s+(?:(?:co\s+)?(?:ten|nick|nickname|name)(?:\s+la\s*gi|\s+gi)?|la\s*ai)\b') {
                    $uidOnlyName = Normalize-MwUid $Matches[1]
                    $plan = @{ action = "check_uid"; target = $uidOnlyName; arg = "ten"; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:check|kt|kiem tra)(?:\s+(?:tt|thong tin|profile|acc))?\s+(.+)$' -and $Matches[1] -notmatch '^(?:mic|alt|acc phu|clone)') {
                    $plan = @{ action = "check_uid"; target = $Matches[1].Trim(); arg = ""; arg2 = ""; reply = "" }
                } elseif ((Test-IsOwnerUin $uin) -and $qNorm -match '^(?:doi\s*giong|phong\s*cach|che\s*do\s*ai|tinh\s*cach)\s+(.+)$') {
                    $newM = $Matches[1].Trim()
                    if ($newM -match '^(?:mac\s*dinh|tu\s*do|reset|binh\s*thuong)$') {
                        $script:AiMood = "tu_do"
                        $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Đã về chế độ ứng biến tự do (tự đổi giọng linh hoạt theo phòng)." }
                    } else {
                        $script:AiMood = $q.Substring($q.IndexOf(' ') + 1).Trim()
                        $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Đã chuyển phong cách AI sang: $($script:AiMood)." }
                    }
                } elseif ($qNorm -match '^(.+?)\s+(?:la\s+|dung\s+|xai\s+|co\s+|o\s+)?(nam hay nu|gioi tinh|trai hay gai|may gi|thiet bi|dien thoai|dt gi|tao acc|ngay tao|bao nhieu coin|coin|acc phu|clone|nuoc nao|quoc gia|ig|insta|instagram|dis|discord|fb|facebook|tik|tiktok|ttok|zalo|tam trang|tieu su|bio|mxh|in4)\b') {
                    $pWho = $Matches[1].Trim()
                    $pAsp = $Matches[2].Trim()
                    $pUid = if ($pWho -match '^(?:toi|self|t|em)$') { $uin }
                        elseif ($pWho -eq 'minh' -and $q -match '(?i)\bmình\b') { $uin }
                        elseif ($pWho -match '^(?:minh|a\s*minh|anh\s*minh|chu\s*phong|host|minhhh&?)$') { Get-ActiveOwnerUin }
                        else { Resolve-TargetUid $pWho $roster $RecentPlayers }
                    if ($pUid) {
                        $ansField = Answer-ProfileFieldQuestion $pUid $pAsp
                        if ($ansField) { $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = $ansField } }
                    }
                } elseif ($qNorm -match '^(?:ai\s*(?:dang\s*)?bi\s*khoa\s*(?:mom|chat)|ds\s*khoa\s*(?:mom|chat))$') {
                    if ($script:HeadlessAiActive) {
                        $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Chế độ điện thoại/Headless không chạy khóa mõm Lua (chỉ có trên MiniGameApp PC)." }
                    } else {
                        $mUids = Get-MutedChatUids
                        if ($mUids.Count -eq 0) {
                            $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Hiện không có ai bị khóa mõm." }
                        } else {
                            $mNames = @($mUids | ForEach-Object { if ($RecentPlayers.ContainsKey($_)) { "$($RecentPlayers[$_])($_)" } else { $_ } })
                            $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Đang bị khóa mõm ($($mUids.Count)): " + ($mNames -join ", ") }
                        }
                    }
                } elseif ($qLow -match '^(?:trong ph[oò]ng c[oó] ai|players|list)$') {
                    $plan = @{ action = "players"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qLow -match '^ai chat nhi[eề]u nh[aấ]t') {
                    $plan = @{ action = "chat_stats"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qLow -match '^(?:t[aắ]t v[eệ] s[iĩ]|t[aắ]t ch[oố]ng ch[uử]i)$') {
                    $plan = @{ action = "guard_off"; target = "0"; arg = ""; arg2 = ""; reply = "Em tắt Vệ sĩ AI cho $(Get-OwnerDisplayName) rồi nha~" }
                } elseif ($qLow -match '^(?:b[aậ]t v[eệ] s[iĩ])(?:\s+(kick|mute|both))?$') {
                    $gm = if ($Matches[1]) { $Matches[1] } else { "mute" }
                    $plan = @{ action = "guard_on"; target = "0"; arg = $gm; arg2 = ""; reply = "Em bật Vệ sĩ AI chế độ $gm cho $(Get-OwnerDisplayName) rồi ạ~" }
                } elseif ($qLow -match '^tr[aạ]ng th[aá]i v[eệ] s[iĩ]') {
                    $plan = @{ action = "guard_status"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:tat|off|huy)\s*(?:anti\s*)?(?:chuyen\s*map|noi\s*phong|chong\s*chuyen\s*map|antimap)$') {
                    $plan = @{ action = "anti_map_off"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:bat|on|mo)\s*(?:anti\s*)?(?:chuyen\s*map|noi\s*phong|chong\s*chuyen\s*map|antimap)$') {
                    $plan = @{ action = "anti_map_on"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:(?:trang\s*thai|check|xem|status)\s*)?(?:anti\s*chuyen\s*map|anti\s*map|chong\s*chuyen\s*map|antimap|anti\s*noi\s*phong)$') {
                    $plan = @{ action = "anti_map_status"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qLow -match '^(?:kick|đá)\s+(\d{5,})$') {
                    $plan = @{ action = "kick"; target = $Matches[1]; arg = ""; arg2 = ""; reply = "Em tiễn $($Matches[1]) khỏi phòng giúp $(Get-OwnerDisplayName) rồi nha~" }
                } elseif ($qNorm -match '^(?:troi\s*toi|de\s*toi|ban\s*dem|toi|dem)$') {
                    $plan = @{ action = "time"; target = "0"; arg = "22"; arg2 = ""; reply = "Em đổi trời sang ban đêm cho $(Get-OwnerDisplayName) rồi nha~" }
                } elseif ($qNorm -match '^(?:troi\s*sang|de\s*sang|ban\s*ngay|sang)$') {
                    $plan = @{ action = "time"; target = "0"; arg = "8"; arg2 = ""; reply = "Trời sáng rồi nè $(Get-OwnerDisplayName) ơi~" }
                } elseif ($qNorm -match '^(?:troi\s*trua|buoi\s*trua|trua)$') {
                    $plan = @{ action = "time"; target = "0"; arg = "12"; arg2 = ""; reply = "Em chỉnh sang buổi trưa cho $(Get-OwnerDisplayName) rồi ạ~" }
                } elseif ($qNorm -match '^(?:mic|dang\s*mic|ai\s*(?:dang\s*)?(?:mo\s*)?mic|ai\s+dang\s+noi|check\s+mic|xem\s+mic)\b') {
                    $plan = @{ action = "micwho"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:troi\s*mua|cho\s*mua|mua)$') {
                    $plan = @{ action = "weather"; target = "0"; arg = "rain"; arg2 = ""; reply = "Em gọi trời mưa cho $(Get-OwnerDisplayName) rồi nha~" }
                } elseif ($qNorm -match '^(?:troi\s*nang|het\s*mua|nang)$') {
                    $plan = @{ action = "weather"; target = "0"; arg = "clear"; arg2 = ""; reply = "Trời nắng đẹp lại rồi nè $(Get-OwnerDisplayName)~" }
                } elseif ($qNorm -match '^(?:xoa\s*quai|despawn)(?:\s+(.+))?$') {
                    $mobArg = if ($Matches[1]) { $Matches[1].Trim() } else { "" }
                    $plan = @{ action = "despawn"; target = "0"; arg = $mobArg; arg2 = ""; reply = "Em dọn sạch quái quanh đây giúp $(Get-OwnerDisplayName) rồi ạ~" }
                } elseif ($qNorm -match '^(?:khoi\s*phu[cn]|reset(?:\s*(?:skin|kich\s*thuoc|size))?)(?:\s+(.+))?$') {
                    $rawR = if ($Matches[1]) { Strip-TargetFillers $Matches[1].Trim() } else { "" }
                    $tgtR = if (-not $rawR) { "0" } elseif ($rawR -match '^(?:all|tat\s*ca|het|ca\s*phong|moi\s*nguoi|toan\s*bo)$') { "all" } else { $uR = Resolve-TargetUid $rawR $roster $RecentPlayers; if ($uR) { $uR } else { $rawR } }
                    $plan = @{ action = "morph"; target = $tgtR; arg = "reset"; arg2 = ""; reply = "Đã khôi phục kích thước, ngoại hình và trạng thái gốc." }
                } elseif ($qNorm -match '^(?:ds|danh\s*sach|list|kho|xem)\s*nhac(?:\s+down(?:loads?)?)?$' -or $qNorm -match '(?:hien\s*tai\s+|bay\s*gio\s+|trong\s*kho\s+|bot\s+|em\s+)?co\s+(?:bao\s*nhieu|nhieu|may|nhung|cac)?\s*(?:bai\s*)?(?:nhac|bai\s*hat)(?:\s+(?:nao|gi|vay|the|a|khong|ko|nhi|the\s*em|vay\s*em))?$' -or $qNorm -match '^(?:ke|liet\s*ke)\s*(?:ten\s*)?(?:cac\s*|nhung\s*)?(?:bai\s*)?(?:nhac|bai\s*hat)') {
                    $plan = @{ action = "music_list"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:doi\s*bai|bai\s*tiep|next\s*nhac|chuyen\s*bai|qua\s*bai)$') {
                    $plan = @{ action = "music_play"; target = "0"; arg = "next"; arg2 = "45"; reply = "" }
                } elseif ($qNorm -match '^(?:(?:thoi|hay|giup|lam\s*on)\s+)?(?:tat|dung|stop|ngung|ngat|huy|bo|im|tắt)\s*(?:tieng\s*)?(?:nhac|bai\s*hat|bai\s*nay|loa\s*nhac|music)(?:\s+(?:di|dum|gium|ho|giup|nha|nhe|nua|ngay|luon|em|oi|a|voi|nao|di\s*em|nha\s*em|nhe\s*em|di\s*nha|di\s*nhe))*$' -or $qNorm -match '^(?:dung|khong|ko)\s+(?:bat|phat|mo)\s*nhac(?:\s+nua)?$' -or $qNorm -match '^\??(?:stopnhac|tatnhac|musicstop|dungnhac|ngungnhac)$' -or $qNorm -match '^nhac\s+(?:stop|tat|dung|ngung|off)(?:\s+(?:di|nha|nhe|dum|gium))?$' -or ($qNorm -match '^(?:tat|stop|dung|ngung)(?:\s+(?:di|dum|gium|ho|nha|nhe|em|oi))?$' -and (Test-AnyMusicPlaying))) {
                    $plan = @{ action = "music_stop"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:tam\s*dung|pause)\s*nhac$' -or $qNorm -match '^nhac\s+(?:pause|tam\s*dung)$') {
                    $plan = @{ action = "music_pause"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:phat\s*tiep|tiep|resume)\s*nhac$' -or $qNorm -match '^nhac\s+(?:resume|tiep)$') {
                    $plan = @{ action = "music_resume"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:eq(?:\s*nhac)?|chinh\s*eq|nhac\s*eq|chinh\s*nhac|nhac)\s+(hifi|chuan|hay|bass|vocal|ro\s*loi|chill|em|raw|goc|off)$' -or $qNorm -match '^(?:bat|tang)\s*bass(?:\s*nhac)?$' -or $qNorm -match '^tat\s*eq$') {
                    $eqCap = if ($Matches.ContainsKey(1)) { ([string]$Matches[1] -replace '\s+', ' ').Trim() } else { '' }
                    $eqMap = @{ 'hifi'='hifi'; 'chuan'='hifi'; 'hay'='hifi'; 'bass'='bass'; 'vocal'='vocal'; 'ro loi'='vocal'; 'chill'='chill'; 'em'='chill'; 'raw'='raw'; 'goc'='raw'; 'off'='raw' }
                    $eqKey = if ($eqCap) { $eqCap } elseif ($qNorm -match 'bass') { 'bass' } elseif ($qNorm -match '^tat\s*eq$') { 'raw' } else { 'hifi' }
                    $eqPreset = if ($eqMap.ContainsKey($eqKey)) { $eqMap[$eqKey] } else { 'hifi' }
                    $plan = @{ action = "music_eq"; target = "0"; arg = $eqPreset; arg2 = ""; reply = "" }
                } elseif ((Test-IsOwnerUin $uin) -and $qNorm -match '^(?:(?:doi|chinh|dat|set|cho)\s+)?(?:mau\s*chu|chu\s*mau|mau\s*chat|chu)\s+(?:thanh\s+|sang\s+|la\s+)?(trang|white|den|black|vang|yellow|xanh|cyan|do|red|hong|pink|tim|purple|#[0-9a-f]{6})$') {
                    $cKey = $Matches[1].Trim()
                    $cMap = @{
                        'trang'='#cffffff'; 'white'='#cffffff';
                        'den'='#c000000'; 'black'='#c000000';
                        'vang'='#Y'; 'yellow'='#Y';
                        'xanh'='#c00e5ff'; 'cyan'='#c00e5ff';
                        'do'='#R'; 'red'='#R';
                        'hong'='#cff66b2'; 'pink'='#cff66b2';
                        'tim'='#cb388ff'; 'purple'='#cb388ff'
                    }
                    $newTag = if ($cKey -match '^#([0-9a-f]{6})$') { "#c" + $Matches[1] } elseif ($cMap.ContainsKey($cKey)) { $cMap[$cKey] } else { "#cffffff" }
                    $script:AiChatColorTag = $newTag
                    Save-AiRoles
                    Write-BridgeLog "[CHAT-COLOR] set=$newTag ($cKey)"
                    $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Em đã đổi màu chữ chat AI sang '$cKey' ($newTag) cho $(Get-OwnerDisplayName) rồi nha~" }
                } elseif ($qNorm -match '^(?:(?:vol(?:um[e]?)?|viol|vlo|vpl|am\s*luong|chinh\s*(?:vol(?:um[e]?)?|am\s*luong))\s*(?:loa|mic|botmic|relay|phong)|(?:volloa|volmic|volbotmic|loa\s*vol|mic\s*vol|botmic\s*vol))\s*[:=]?\s*(\d{1,3})\s*%?$') {
                    $plan = @{ action = "botmic_vol"; target = "0"; arg = $Matches[1]; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:(?:tang|cho|chinh)\s+)?(?:loa|mic|botmic)\s+(?:to|lon|tang)(?:\s*(?:len|hon|them|nua))?(?:\s+(\d{1,3}))?$' -or $qNorm -match '^tang\s+(?:vol|am\s*luong)\s*(?:loa|mic|botmic)(?:\s+(\d{1,3}))?$') {
                    $deltaUp = if ($Matches[1] -and $Matches[1] -match '^\d+$') { [int]$Matches[1] } else { 25 }
                    $plan = @{ action = "botmic_vol"; target = "0"; arg = "+$deltaUp"; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:(?:giam|ha|cho|chinh)\s+)?(?:loa|mic|botmic)\s+(?:nho|be|giam|xuong)(?:\s*(?:lai|xuong|bot|hon|di))?(?:\s+(\d{1,3}))?$' -or $qNorm -match '^(?:giam|ha)\s+(?:vol|am\s*luong)\s*(?:loa|mic|botmic)(?:\s+(\d{1,3}))?$') {
                    $deltaDn = if ($Matches[1] -and $Matches[1] -match '^\d+$') { [int]$Matches[1] } else { 25 }
                    $plan = @{ action = "botmic_vol"; target = "0"; arg = "-$deltaDn"; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:(?:vol(?:um[e]?)?|viol|vlo|vpl)(?:\s*nhac)?|volnhac|am\s*luong(?:\s*nhac)?|chinh\s*(?:vol(?:um[e]?)?|am\s*luong|nhac)|nhac\s*(?:vol|viol))\s*[:=]?\s*(\d{1,3})\s*%?$') {
                    $plan = @{ action = "music_vol"; target = "0"; arg = $Matches[1]; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:nhac|trang\s*thai\s*nhac|music)$') {
                    $plan = @{ action = "music_status"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qLow -match '^(?:nh[aạ]c|b[aậ]t\s*(?:nh[aạ]c|b[aà]i)|m[oở]\s*(?:nh[aạ]c|b[aà]i)|ph[aá]t\s*(?:nh[aạ]c|b[aà]i)|play|music)\s+(.+)$') {
                    $rawSong = $Matches[1].Trim()
                    $mVol = "45"
                    if ($rawSong -match '(?i)(?:^|\s)(?:vol(?:ume)?|am\s*luong|âm\s*lượng)\s*[:=]?\s*(\d{1,3})\s*%?(?=\s|$)') {
                        $mVol = $Matches[1]
                        $rawSong = ($rawSong -replace '(?i)(?:^|\s)(?:vol(?:ume)?|am\s*luong|âm\s*lượng)\s*[:=]?\s*\d{1,3}\s*%?(?=\s|$)', ' ').Trim()
                    } elseif ($rawSong -match '(?i)\s+(\d{1,3})%$') {
                        $mVol = $Matches[1]
                        $rawSong = ($rawSong -replace '(?i)\s+\d{1,3}%$', '').Trim()
                    }
                    $plan = @{ action = "music_play"; target = "0"; arg = $rawSong; arg2 = $mVol; reply = "" }
                } elseif ($qNorm -match '^(?:khoa|tat|cam|kick|mute)\s*(?:mic|voice)(?:\s+(.+))?$') {
                    $rawM = if ($Matches[1]) { $Matches[1].Trim() } else { "all" }
                    if ($q.Trim() -match '(?i)^(?:kh[oóòỏõọ]a|t[aắằẳẵặ]t|c[aấầẩẫậ]m|kick|mute)\s*(?:mic|voice)\s+(.+)$') {
                        $rawM = $Matches[1].Trim()
                    }
                    $secM = "3600"
                    if ($rawM -match '(?i)^(.+?)\s+(\d{2,4})\s*(?:s|gi[aâ]y)$' -or $rawM -match '^(\d{5,12})\s+(\d{2,4})$') {
                        $rawM = $Matches[1].Trim()
                        $secM = $Matches[2]
                    }
                    $tgtM = if ($rawM) { Strip-TargetFillers $rawM } else { "all" }
                    $plan = @{ action = "miclock"; target = $tgtM; arg = $secM; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:mo|unmute|tha|bo\s*khoa)\s*(?:mic|voice)(?:\s+(.+))?$') {
                    $rawUm = if ($Matches[1]) { $Matches[1].Trim() } else { "all" }
                    if ($q.Trim() -match '(?i)^(?:m[oởỡợòóỏ]|unmute|th[aả]|b[oỏ]\s*kh[oó]a)\s*(?:mic|voice)\s+(.+)$') {
                        $rawUm = $Matches[1].Trim()
                    }
                    $tgtM = if ($rawUm) { Strip-TargetFillers $rawUm } else { "all" }
                    $plan = @{ action = "micunlock"; target = $tgtM; arg = ""; arg2 = ""; reply = "" }
                } elseif ($qNorm -match '^(?:tat|mo)\s*khien(?:\s+ui)?$' -or $qNorm -match '^sua\s*map$') {
                    if (-not (Test-IsOwnerUin $uin)) {
                        Write-BridgeLog "[DENY] $uin tried ui_shield_off"
                        $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = $OwnerDenyMsg }
                    } elseif ($script:HeadlessAiActive) {
                        $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Chế độ điện thoại/Headless không chạy khiên UI Lua (chỉ có trên MiniGameApp PC)." }
                    } else {
                        $shRes = Invoke-IpcEval "if type(_mw_ui_shield)=='table' then _mw_ui_shield_strict_manual=false; _mw_ui_shield.blockCustomUi=false; _mw_ui_shield.blockGraphicsAndBoard=false; _mw_ui_shield.blockDialogsAndBox=false; _mw_ui_shield.blockTimerBanner=false; _mw_ui_shield.blockRemoteBroadcastUi=false; _mw_ui_shield.blockHudHide=false; _mw_ui_shield.blockScreenEffect=false; _mw_ui_shield.blockTipsFlood=false; _mw_ui_shield.blockLagFlood=false; _mw_ui_shield.maxBlockEditPerSec=500; _mw_ui_shield.maxWorldSpawnPerSec=200; _mw_ui_shield.maxMergeBatch=500; _mw_ui_shield.maxTasksPerSec=1000; _mw_ui_shield.maxSameTaskPerSec=200; return 'OK' else return 'ERR_NO_SHIELD' end"
                        $shOk = ($shRes -and $shRes.ok -and [string]$shRes.result -eq 'OK')
                        $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = $(if ($shOk) { "Đã tắt khiên bảo vệ thành công." } else { "Không tìm thấy khiên bảo vệ đang hoạt động." }) }
                    }
                } elseif ($qNorm -match '^bat\s*khien(?:\s+ui)?$') {
                    if (-not (Test-IsOwnerUin $uin)) {
                        Write-BridgeLog "[DENY] $uin tried ui_shield_on"
                        $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = $OwnerDenyMsg }
                    } elseif ($script:HeadlessAiActive) {
                        $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = "Chế độ điện thoại/Headless không chạy khiên UI Lua (chỉ có trên MiniGameApp PC)." }
                    } else {
                        $shRes = Invoke-IpcEval "if type(_mw_ui_shield)=='table' then _mw_ui_shield_strict_manual=true; _mw_ui_shield.blockCustomUi=true; _mw_ui_shield.blockGraphicsAndBoard=true; _mw_ui_shield.blockDialogsAndBox=true; _mw_ui_shield.blockTimerBanner=true; _mw_ui_shield.blockRemoteBroadcastUi=true; _mw_ui_shield.blockHudHide=true; _mw_ui_shield.blockScreenEffect=true; _mw_ui_shield.blockTipsFlood=true; _mw_ui_shield.blockLagFlood=true; _mw_ui_shield.maxBlockEditPerSec=6; _mw_ui_shield.maxWorldSpawnPerSec=5; _mw_ui_shield.maxMergeBatch=30; _mw_ui_shield.maxTasksPerSec=90; _mw_ui_shield.maxSameTaskPerSec=10; return 'OK' else return 'ERR_NO_SHIELD' end"
                        $shOk = ($shRes -and $shRes.ok -and [string]$shRes.result -eq 'OK')
                        $plan = @{ action = "chat"; target = "0"; arg = ""; arg2 = ""; reply = $(if ($shOk) { "Đã bật khiên bảo vệ thành công." } else { "Không tìm thấy khiên bảo vệ đang hoạt động." }) }
                    }
                } elseif ($qNorm -notmatch '\b(roi|va)\b' -and $qNorm -notmatch '[,;]') {
                    if ($qNorm -match '^(?:ket\s*ban|kb|add\s*friend|them\s*ban)\s+(?:voi\s+)?(?:all|tat\s*ca|het|ca\s*phong|moi\s*nguoi)$') {
                        $plan = @{ action = "ketban"; target = "others"; arg = ""; arg2 = ""; reply = "Đã gửi ép kết bạn cả phòng và bật tự động duyệt." }
                    } elseif ($qNorm -match '^(?:ket\s*ban|kb|add\s*friend|them\s*ban)\s+(?:voi\s+|cho\s+|nguoi\s+)?(.+)$') {
                        $tU = Resolve-TargetUid $Matches[1].Trim() $roster $RecentPlayers
                        if ($tU -and (-not (Test-IsOwnerUin $tU))) { $plan = @{ action = "ketban"; target = $tU; arg = ""; arg2 = ""; reply = "Đã gửi ép kết bạn với $($Matches[1].Trim()) và bật tự động duyệt." } }
                    } elseif ($qNorm -match '^(?:kill|giet|diet)\s+(?:all|tat\s*ca|het|ca\s*phong|moi\s*nguoi)$') {
                        $plan = @{ action = "kill"; target = "others"; arg = ""; arg2 = ""; reply = "Đã quét sạch cả phòng." }
                    } elseif ($qNorm -match '^(?:kill|giet)\s+(.+)$') {
                        $tU = Resolve-TargetUid $Matches[1].Trim() $roster $RecentPlayers
                        if ($tU -and (-not (Test-IsOwnerUin $tU))) { $plan = @{ action = "kill"; target = $tU; arg = ""; arg2 = ""; reply = "Đã xử lý $($Matches[1].Trim())." } }
                    } elseif ($qNorm -match '^(?:hut|keo|loi|gom|tp)(?:\s+(?:all|tat\s*ca|het|ca\s*phong|moi\s*nguoi|toan\s*bo))?\s+(?:ra\s*day|lai\s*day|toi\s*day|den\s*day|toi\s*toi|ve\s*day|qua\s*day|vao\s*day|sang\s*day|xuong\s*day|len\s*day|o\s*day|ve\s*cho\s*toi|lai\s*cho\s*toi|ra\s*cho\s*toi|cho\s*toi)$' -or $qNorm -match '^(?:hut|keo|loi|gom|tp)\s+(?:all|tat\s*ca|het|ca\s*phong|moi\s*nguoi|toan\s*bo)$') {
                        $plan = @{ action = "tp_here"; target = "others"; arg = ""; arg2 = ""; reply = "Đã kéo tất cả về chỗ chủ phòng." }
                    } elseif ($qNorm -match '^(?:hut|keo|loi|gom)\s+(.+?)(?:\s+(?:ra\s*day|lai\s*day|toi\s*day|den\s*day|toi\s*toi|ve\s*day|qua\s*day|vao\s*day|sang\s*day|xuong\s*day|len\s*day|o\s*day|ve\s*cho\s*toi|lai\s*cho\s*toi|ra\s*cho\s*toi|cho\s*toi))?$') {
                        $rawPull = Strip-TargetFillers $Matches[1].Trim()
                        if ($rawPull -match '^(?:all|tat\s*ca|het|ca\s*phong|moi\s*nguoi|toan\s*bo)$') {
                            $plan = @{ action = "tp_here"; target = "others"; arg = ""; arg2 = ""; reply = "Đã kéo tất cả về chỗ chủ phòng." }
                        } else {
                            $tU = Resolve-TargetUid $rawPull $roster $RecentPlayers
                            if ($tU -and (-not (Test-IsOwnerUin $tU))) { $plan = @{ action = "tp_here"; target = $tU; arg = ""; arg2 = ""; reply = "Đã kéo $rawPull tới chỗ chủ phòng." } }
                        }
                    } elseif ($qNorm -match '^(?:dong\s*bang|freeze)\s+(?:all|tat\s*ca|het|ca\s*phong)$') {
                        $plan = @{ action = "freeze"; target = "others"; arg = ""; arg2 = ""; reply = "Đã đóng băng cả phòng." }
                    } elseif ($qNorm -match '^(?:dong\s*bang|freeze)\s+(.+)$') {
                        $tU = Resolve-TargetUid $Matches[1].Trim() $roster $RecentPlayers
                        if ($tU -and (-not (Test-IsOwnerUin $tU))) { $plan = @{ action = "freeze"; target = $tU; arg = ""; arg2 = ""; reply = "Đã đóng băng $($Matches[1].Trim())." } }
                    } elseif ($qNorm -match '^(?:khoa\s*chan|lock)\s+(?:all|tat\s*ca|het|ca\s*phong)$') {
                        $plan = @{ action = "lock"; target = "others"; arg = ""; arg2 = ""; reply = "Đã khóa chân cả phòng." }
                    } elseif ($qNorm -match '^(?:khoa\s*chan|lock)\s+(.+)$') {
                        $tU = Resolve-TargetUid $Matches[1].Trim() $roster $RecentPlayers
                        if ($tU -and (-not (Test-IsOwnerUin $tU))) { $plan = @{ action = "lock"; target = $tU; arg = ""; arg2 = ""; reply = "Đã khóa chân $($Matches[1].Trim())." } }
                    } elseif ($qNorm -match '^(?:mo\s*khoa|unlock)\s+(?:all|tat\s*ca|het|ca\s*phong)$') {
                        $plan = @{ action = "unlock"; target = "others"; arg = ""; arg2 = ""; reply = "Đã mở khóa cả phòng." }
                    } elseif ($qNorm -match '^(?:mo\s*khoa|unlock)\s+(.+)$') {
                        $tU = Resolve-TargetUid $Matches[1].Trim() $roster $RecentPlayers
                        if ($tU) { $plan = @{ action = "unlock"; target = $tU; arg = ""; arg2 = ""; reply = "Đã mở khóa cho $($Matches[1].Trim())." } }
                    } elseif ($qNorm -match '^(?:nem\s*hu\s*khong|void)\s+(?:all|tat\s*ca|het|ca\s*phong)$') {
                        $plan = @{ action = "void"; target = "others"; arg = ""; arg2 = ""; reply = "Đã ném cả phòng xuống hư không." }
                    } elseif ($qNorm -match '^(?:nem\s*hu\s*khong|void)\s+(.+)$') {
                        $tU = Resolve-TargetUid $Matches[1].Trim() $roster $RecentPlayers
                        if ($tU -and (-not (Test-IsOwnerUin $tU))) { $plan = @{ action = "void"; target = $tU; arg = ""; arg2 = ""; reply = "Đã ném $($Matches[1].Trim()) xuống hư không." } }
                    } elseif ($qNorm -match '^(?:bien\s*cho|dog)\s+(?:all|tat\s*ca|het|ca\s*phong)$') {
                        $plan = @{ action = "dog"; target = "others"; arg = ""; arg2 = ""; reply = "Đã biến cả phòng thành chó." }
                    } elseif ($qNorm -match '^(?:bien\s*cho|dog)\s+(.+)$') {
                        $tU = Resolve-TargetUid $Matches[1].Trim() $roster $RecentPlayers
                        if ($tU -and (-not (Test-IsOwnerUin $tU))) { $plan = @{ action = "dog"; target = $tU; arg = ""; arg2 = ""; reply = "Đã biến $($Matches[1].Trim()) thành chó." } }
                    } elseif ($qNorm -match '^(?:xoa\s*tui|clearbag)\s+(?:all|tat\s*ca|het|ca\s*phong)$') {
                        $plan = @{ action = "clearbag"; target = "others"; arg = ""; arg2 = ""; reply = "Đã xóa túi đồ cả phòng." }
                    } elseif ($qLow -match '^fake\s*chat\s+(.+?)\s+(?:l[aà]|n[oó]i)\s+(.+)$') {
                        $tU = Resolve-TargetUid $Matches[1].Trim() $roster $RecentPlayers
                        $fTgt = if ($tU) { $tU } else { $Matches[1].Trim() }
                        $plan = @{ action = "fake_chat"; target = $fTgt; arg = $Matches[2].Trim(); arg2 = $Matches[1].Trim(); reply = "" }
                    } elseif ($qNorm -match '^(?:chinh|cho|set)\s+(?:(?:mau|may|hp)\s+)?(.+?)\s+(?:con\s+|ve\s+|thanh\s+)?(\d+(?:\.\d+)?)\s*(?:mau|may|hp)?$') {
                        $tU = Resolve-TargetUid $Matches[1].Trim() $roster $RecentPlayers
                        $hpNum = [Math]::Max(1, [int][Math]::Ceiling([double]$Matches[2]))
                        if ($tU) { $plan = @{ action = "set_hp"; target = $tU; arg = [string]$hpNum; arg2 = ""; reply = "Đã chỉnh máu $($Matches[1].Trim()) thành $hpNum." } }
                    } elseif ($qNorm -match '^(?:cho|bien)\s+(.+?)\s+(?:thanh|lam)\s+(.+)$') {
                        $tU = Resolve-TargetUid $Matches[1].Trim() $roster $RecentPlayers
                        if ($tU) { $plan = @{ action = "morph"; target = $tU; arg = $Matches[2].Trim(); arg2 = ""; reply = "Đã biến $($Matches[1].Trim()) thành $($Matches[2].Trim())." } }
                    } elseif ($qNorm -match '^(?:hieu\s*ung|effect)\s+(?:len\s+|cho\s+)?(.+)$') {
                        $tU = Resolve-TargetUid $Matches[1].Trim() $roster $RecentPlayers
                        if ($tU) { $plan = @{ action = "effect"; target = $tU; arg = "1001"; arg2 = ""; reply = "Đã bật hiệu ứng lên $($Matches[1].Trim())." } }
                    } elseif ($qNorm -match '^(?:khoa|tat|cam|mute)\s*(?:chat|mom)\s+(.+)$') {
                        $tU = Resolve-TargetUid $Matches[1].Trim() $roster $RecentPlayers
                        if ($tU -and (-not (Test-IsOwnerUin $tU))) { $plan = @{ action = "mute_chat"; target = $tU; arg = ""; arg2 = ""; reply = "Đã khóa mõm $($Matches[1].Trim())." } }
                    } elseif ($qNorm -match '^(?:mo\s*khoa\s*mom|mo\s*mom|tha\s*mom|mo\s*chat|unmute\s*chat)(?:\s+(.+))?$') {
                        if ($script:HeadlessAiActive) {
                            $plan = @{ action = "unmute_chat"; target = "0"; arg = ""; arg2 = ""; reply = "" }
                        } else {
                            $rawU = if ($Matches[1]) { $Matches[1].Trim() } else { "" }
                            $tU = if ($rawU -match '^(?:all|tat\s*ca|het|ca\s*phong)$') { "all" } elseif ($rawU) { Resolve-TargetUid $rawU $roster $RecentPlayers } elseif ($script:LastMutedUid) { $script:LastMutedUid } else { $ml = Get-MutedChatUids; if ($ml.Count -gt 0) { $ml[$ml.Count - 1] } else { "" } }
                            if ($tU -and (-not (Test-IsOwnerUin $tU))) { $plan = @{ action = "unmute_chat"; target = $tU; arg = ""; arg2 = ""; reply = "Đã mở khóa mõm." } }
                        }
                    } elseif ($qLow -match '^(kick|đá|da|đuổi|duoi|ban|cấm|cam)\s+(.+)$') {
                        $kbVerb = $Matches[1]
                        $kbTargetRaw = $Matches[2].Trim()
                        $isBan = ($kbVerb -eq 'ban' -or $kbVerb -eq 'cấm' -or $kbVerb -eq 'cam')
                        $tU = Resolve-TargetUid $kbTargetRaw $roster $RecentPlayers
                        if ($tU -and (-not (Test-IsOwnerUin $tU))) { $plan = @{ action = "kick"; target = $tU; arg = $(if($isBan){"ban"}else{""}); arg2 = ""; reply = "Đã đá $kbTargetRaw khỏi phòng." } }
                    } elseif ($qNorm -match '^(?:hat\s*tung|launch)\s+(.+)$') {
                        $tU = Resolve-TargetUid $Matches[1].Trim() $roster $RecentPlayers
                        if ($tU -and (-not (Test-IsOwnerUin $tU))) { $plan = @{ action = "launch"; target = $tU; arg = ""; arg2 = ""; reply = "Đã hất tung $($Matches[1].Trim())." } }
                    } elseif ($qNorm -match '^(?:hoi\s*mau|heal)(?:\s+(?:cho\s+)?(.+))?$') {
                        $tRaw = if ($Matches[1]) { $Matches[1].Trim() } else { "" }
                        $tU = if ($tRaw) { Resolve-TargetUid $tRaw $roster $RecentPlayers } else { $uin }
                        if ($tU) { $plan = @{ action = "heal"; target = $tU; arg = "100"; arg2 = ""; reply = "Đã hồi máu xong." } }
                    } elseif ($qNorm -match '^(?:bat\s*tu|god)$') {
                        $plan = @{ action = "god"; target = $uin; arg = ""; arg2 = ""; reply = "Đã bật chế độ bất tử." }
                    } elseif ($qNorm -match '^(?:bay|fly)$') {
                        $plan = @{ action = "fly"; target = $uin; arg = ""; arg2 = ""; reply = "Đã bật chế độ bay." }
                    } elseif ($qNorm -match '^(?:toc\s*do|speed)\s+(\d+)$') {
                        $plan = @{ action = "run_speed"; target = $uin; arg = $Matches[1]; arg2 = ""; reply = "Đã chỉnh tốc độ thành $($Matches[1])." }
                    } elseif ($qNorm -match '^(?:nhay\s*cao|jump)\s+(\d+)$') {
                        $plan = @{ action = "jump_power"; target = $uin; arg = $Matches[1]; arg2 = ""; reply = "Đã chỉnh lực nhảy thành $($Matches[1])." }
                    } elseif ($qNorm -match '^(?:to\s*len|scale)\s+(\d+(?:\.\d+)?)$') {
                        $plan = @{ action = "scale"; target = $uin; arg = $Matches[1]; arg2 = ""; reply = "Đã phóng to $($Matches[1]) lần." }
                    } elseif ($qNorm -match '^(?:nho\s*lai)$') {
                        $plan = @{ action = "scale"; target = $uin; arg = "0.5"; arg2 = ""; reply = "Đã thu nhỏ nhân vật." }
                    } elseif ($qNorm -match '^(?:chinh|set|dat)\s+(?:(?:kich|kick)\s*thuoc|size|scale)\s+(.+?)\s+(?:thanh\s+|ve\s+|la\s+)?(\d+(?:\.\d+)?)$') {
                        $rawS = Strip-TargetFillers $Matches[1].Trim()
                        $scVal = $Matches[2]
                        $tU = if ($rawS -match '^(?:all|tat\s*ca|het|ca\s*phong|moi\s*nguoi|toan\s*bo)$') { "all" } elseif ($rawS -match '^(?:toi|minh|self)$') { $uin } else { Resolve-TargetUid $rawS $roster $RecentPlayers }
                        if ($tU) { $plan = @{ action = "scale"; target = $tU; arg = $scVal; arg2 = ""; reply = "Đã chỉnh kích thước $rawS thành $scVal." } }
                    } elseif ($qNorm -match '^(?:chinh|set|dat)\s+(.+?)\s+(?:kich|kick)\s*thuoc\s+(?:thanh\s+|ve\s+|la\s+)?(\d+(?:\.\d+)?)$') {
                        $rawS = Strip-TargetFillers $Matches[1].Trim()
                        $scVal = $Matches[2]
                        $tU = if ($rawS -match '^(?:all|tat\s*ca|het|ca\s*phong|moi\s*nguoi|toan\s*bo)$') { "all" } elseif ($rawS -match '^(?:toi|minh|self)$') { $uin } else { Resolve-TargetUid $rawS $roster $RecentPlayers }
                        if ($tU) { $plan = @{ action = "scale"; target = $tU; arg = $scVal; arg2 = ""; reply = "Đã chỉnh kích thước $rawS thành $scVal." } }
                    } elseif ($qNorm -match '^(?:chinh|set|dat)\s+(?:(?:kich|kick)\s*thuoc\s+|size\s+|scale\s+)?(\d+(?:\.\d+)?)\s+(?:cho\s+)?(all|tat\s*ca|het|ca\s*phong|moi\s*nguoi|toan\s*bo)$') {
                        $plan = @{ action = "scale"; target = "all"; arg = $Matches[1]; arg2 = ""; reply = "Đã chỉnh kích thước cả phòng thành $($Matches[1])." }
                    } elseif ($qNorm -match '^(?:tao|goi|trieu\s*hoi|tha|sinh|spawn)\s+(\d{1,3})\s*x?\s*(?:con\s+)?(quai\s*vat|quai|ga|vit|cuu|de|bo|trau|lon|heo|soi|cao|meo|gau\s*truc|gau|cho|cun|da\s*nhan|khung\s*long|rong|monster|zombie|xac\s*song|nguoi\s*rung|\d{4})(?:\s+(?:cho|tai|o|gan)\s+(.+))?$') {
                        $mCnt = [Math]::Min(200, [Math]::Max(1, [int]$Matches[1]))
                        $mKind = $Matches[2].Trim()
                        $mId = [string](Resolve-MobId $mKind 3101)
                        $mTgt = if ($Matches[3]) { $uM = Resolve-TargetUid $Matches[3].Trim() $roster $RecentPlayers; if ($uM) { $uM } else { $uin } } else { $uin }
                        $plan = @{ action = "spawn_mob"; target = $mTgt; arg = $mId; arg2 = [string]$mCnt; reply = "Đã thả $mCnt con $mKind ngay tại chỗ." }
                    } elseif ($qNorm -match '^(?:tao|goi|trieu\s*hoi|tha|sinh|spawn)\s+(?:con\s+)?(quai\s*vat|quai|ga|vit|cuu|de|bo|trau|lon|heo|soi|cao|meo|gau\s*truc|gau|cho|cun|da\s*nhan|khung\s*long|rong|monster|zombie|xac\s*song|nguoi\s*rung|\d{4})(?:\s+x?\s*(\d{1,3})\s*(?:con)?)?(?:\s+(?:cho|tai|o|gan)\s+(.+))?$') {
                        $mKind = $Matches[1].Trim()
                        $mCnt = if ($Matches[2]) { [Math]::Min(200, [Math]::Max(1, [int]$Matches[2])) } else { 1 }
                        $mId = [string](Resolve-MobId $mKind 3101)
                        $mTgt = if ($Matches[3]) { $uM = Resolve-TargetUid $Matches[3].Trim() $roster $RecentPlayers; if ($uM) { $uM } else { $uin } } else { $uin }
                        $plan = @{ action = "spawn_mob"; target = $mTgt; arg = $mId; arg2 = [string]$mCnt; reply = "Đã thả $mCnt con $mKind ngay tại chỗ." }
                    }
                }
                }
                $isFastPlan = ($null -ne $plan)
                if (-not $plan) {
                    if (Test-IsOwnerUin $uin) { Learn-FromRoomChat $uin $spk $q $true }
                    if ($null -eq $recentChatText) { $recentChatText = Get-RecentRoomChat }
                    $pCnt = if ($roster) { ($roster -split '\|').Count } else { 0 }
                    $liveWorldExtra = ""
                    try {
                        $ctxLua = @'
local mapName = ''
pcall(function()
  if GameData and GameData.RoomInfo and GameData.RoomInfo.RoomName then mapName = tostring(GameData.RoomInfo.RoomName) end
  if mapName == '' and RoomInteractiveData and RoomInteractiveData.m_RoomName then mapName = tostring(RoomInteractiveData.m_RoomName) end
end)
local rows = {}
if ClientCurGame and ClientCurGame.getNumPlayerBriefInfo then
  local n = math.min(ClientCurGame:getNumPlayerBriefInfo() or 0, 12)
  for i = 0, n - 1 do
    local b = ClientCurGame:getPlayerBriefInfo(i)
    if b and b.uin then
      local u = tonumber(b.uin)
      local nm = tostring(b.nick or b.name or u)
      local posStr = '?'
      if GameVmSeversList and GameVmSeversList.actor and GameVmSeversList.actor.getPosition then
        local ok, rc, x, y, z = pcall(function() return GameVmSeversList.actor:getPosition(u) end)
        if ok and rc == 0 and x and y and z then
          posStr = string.format('%d,%d,%d', math.floor(x), math.floor(y), math.floor(z))
        end
      end
      local hpStr = '?'
      if GameVmSeversList and GameVmSeversList.player and GameVmSeversList.player.getAttr then
        local okH, rcH, hp = pcall(function() return GameVmSeversList.player:getAttr(u, 2) end)
        if okH and rcH == 0 and hp then hpStr = tostring(math.floor(hp)) end
      end
      table.insert(rows, string.format('%s(%s):(%s)HP=%s', nm, tostring(u), posStr, hpStr))
    end
  end
end
return 'Map=' .. (mapName ~= '' and mapName or '?') .. ' | ToaDo_HP=[' .. table.concat(rows, '; ') .. ']'
'@
                        $lwRes = Invoke-IpcEval $ctxLua
                        if ($lwRes -and $lwRes -is [string] -and $lwRes.StartsWith("Map=")) {
                            $liveWorldExtra = " | " + $lwRes
                        }
                    } catch {}
                    $roomStateText = "Gio=$(Get-Date -Format 'HH:mm') | SoNguoi=$pCnt | QuyenChuPhong=$($script:IsHost) | VeSiAI=$(if($GuardEnabled){"$GuardMode($GuardWarnLimit)"}else{'TAT'}) | KhoaMicCaPhong=$($script:MicLockAll) | AutoKick=$($AutoKickSet.Count) | AutoKill=$($AutoKillSet.Count)$liveWorldExtra"
                    $pMemText = if ($PlayerMemory.ContainsKey($uin) -and $PlayerMemory[$uin].Count -gt 0) { ($PlayerMemory[$uin] -join " ; ") } else { "(chua co)" }
                    $plan = Ask-GeminiAssistant $uin $spk $roster $recentPlayersText $recentChatText $histText $q $roomStateText $pMemText
                    # Chan LLM doan nham toichuphong/toikhach khi nguoi goi khong he yeu cau doi vai tro
                    if ($plan -and ($plan.action -in @("toichuphong","toikhach")) -and $qNorm -notmatch '\b(chu\s*phong|che\s*do\s*khach|toi\s*la\s*khach|quyen\s*chu)\b') {
                        Write-BridgeLog "[GUARD-ACT] Chan LLM hallucinate $($plan.action) cho '$q' -> ep chat"
                        $plan.action = "chat"
                        $plan.actions = @()
                        if (-not $plan.reply) { $plan.reply = "Chưa rõ ý lệnh đó, thử nói cụ thể hơn xem." }
                    }
                    if ($plan.model) { Write-BridgeLog "[LLM] $($plan.model) -> act=$($plan.action) chain=$(if($plan.actions){$plan.actions.Count}else{0})" }
                }
                $act = [string]$plan.action
                if ($act -in @("stop_all","tat_all","off_all","disconnect_all")) { $act = "botmic_stop"; $plan.arg = "both" }
                elseif ($act -in @("find_rooms","list_rooms","search_rooms","quet_phong")) { $act = "scan_rooms"; if (-not $plan.arg) { $plan.arg = "both" }; if (-not $plan.arg2) { $plan.arg2 = "dong" } }
                elseif ($act -in @("connect_busy","find_busy","auto_connect","find_and_connect")) { $act = "find_connect_busy"; if (-not $plan.arg) { $plan.arg = "both|both|1" } }
                $replyLines = @()
                $execFailed = $false
                if ($plan.reply) { $replyLines = @($plan.reply) }
                if ($act -eq "web_search") {
                    $wQ = if ($plan.arg) { [string]$plan.arg } else { $q }
                    $wAns = Invoke-LiveWebSearchAnswer $wQ $spk (Test-IsOwnerUin $uin)
                    $replyLines = @($wAns)
                    Write-BridgeLog "[WEB_SEARCH] '$wQ' -> $wAns"
                } elseif ($act -eq "check_ig") {
                    $igArg = if ($plan.arg) { [string]$plan.arg } elseif ($plan.target -and $plan.target -ne "0") { [string]$plan.target } else { "" }
                    $igArg = $igArg.Trim()
                    if (-not $igArg) {
                        $replyLines = @("Thiếu tên hoặc link Instagram cần tra (VD: /AI tra ig jollibee).")
                    } else {
                        $igAns = @(Get-InstagramProfile $igArg)
                        $replyLines = $igAns
                        Write-BridgeLog "[IG_CHECK] '$igArg' -> $($igAns -join ' || ')"
                    }
                } elseif ($act -eq "check_discord") {
                    $disArg = if ($plan.arg) { [string]$plan.arg } elseif ($plan.target -and $plan.target -ne "0") { [string]$plan.target } else { "" }
                    $disArg = $disArg.Trim()
                    if (-not $disArg) {
                        $replyLines = @("Thiếu ID, username hoặc link mời Discord cần tra (VD: /AI tra dis 1133687971560816681).")
                    } else {
                        $disAns = @(Get-DiscordProfile $disArg)
                        $replyLines = $disAns
                        Write-BridgeLog "[DIS_CHECK] '$disArg' -> $($disAns -join ' || ')"
                    }
                } elseif ($act -eq "check_tiktok") {
                    $ttArg = if ($plan.arg) { [string]$plan.arg } elseif ($plan.target -and $plan.target -ne "0") { [string]$plan.target } else { "" }
                    $ttArg = $ttArg.Trim()
                    if (-not $ttArg) {
                        $replyLines = @("Thiếu username, ID hoặc link TikTok cần tra (VD: /AI check tiktok datvilla94).")
                    } else {
                        $ttAns = @(Get-TikTokProfile $ttArg)
                        $replyLines = $ttAns
                        Write-BridgeLog "[TT_CHECK] '$ttArg' -> $($ttAns -join ' || ')"
                    }
                } elseif ($act -eq "soi_all") {
                    $soiArg = if ($plan.arg) { [string]$plan.arg } elseif ($plan.target -and $plan.target -ne "0") { [string]$plan.target } else { "" }
                    $soiAns = @(Invoke-SocialCombinedSoi $soiArg $roster $RecentPlayers)
                    $replyLines = $soiAns
                    Write-BridgeLog "[SOI_ALL] '$soiArg' -> $($soiAns -join ' || ')"
                } elseif ($act -eq "analyze_social") {
                    $anAns = @(Invoke-SocialAiAnalysis ([string]$plan.arg) ([string]$plan.arg2) $q (Test-IsOwnerUin $uin))
                    $replyLines = $anAns
                    Write-BridgeLog "[SOCIAL_AI] $($plan.arg):$($plan.arg2) -> $($anAns -join ' || ')"
                } elseif ($act -eq "check_uid") {
                    $tUid = Resolve-TargetUid $plan.target $roster $RecentPlayers
                    if (-not $tUid -and $plan.target -match '\b(\d{5,12})\b') { $tUid = Normalize-MwUid $Matches[1] }
                    if (-not $tUid -and $qNorm -match '\b(\d{5,12})\b') { $tUid = Normalize-MwUid $Matches[1] }
                    if (-not $tUid) {
                        if ($qNorm -match '\b(chu phong|anh minh|a minh|minhhh)\b' -or ($qNorm -match '\bminh\b' -and $q -notmatch '(?i)\bmình\b')) { $tUid = Get-ActiveOwnerUin }
                        elseif ($qNorm -match '\b(toi|minh|self)\b') { $tUid = $uin }
                        else { $replyLines = @("Không tìm thấy người chơi '$($plan.target)' để check.") }
                    }
                    if ($tUid) {
                        $wantFull = ($qNorm -match '\b(full|het|tat\s*ca|chi\s*tiet|toan\s*bo)\b')
                        $fieldReq = if ($plan.arg) { ([string]$plan.arg).Trim().ToLower() } else { "" }
                        if (-not $fieldReq -and (-not $wantFull)) {
                            if ($qNorm -match '\b(ten|nick|nickname|name|la\s*ai)\b') { $fieldReq = "ten" }
                            elseif ($qNorm -match '\b(online|offline|dang\s*o\s*dau|o\s*phong|trong\s*phong)\b') { $fieldReq = "online" }
                            elseif ($qNorm -match '\b(may\s*gi|thiet\s*bi|dien\s*thoai|dt\s*gi)\b') { $fieldReq = "thiet bi" }
                            elseif ($qNorm -match '\b(gioi\s*tinh|nam\s*hay\s*nu|trai\s*hay\s*gai)\b') { $fieldReq = "gioi tinh" }
                            elseif ($qNorm -match '\b(ngay\s*tao|tao\s*acc)\b') { $fieldReq = "ngay tao" }
                            elseif ($qNorm -match '\b(coin|bean|nap)\b') { $fieldReq = "coin" }
                            elseif ($qNorm -match '\b(tam\s*trang|tieu\s*su|bio)\b') { $fieldReq = "bio" }
                            elseif ($qNorm -match '\b(ig|insta|instagram)\b') { $fieldReq = "ig" }
                            elseif ($qNorm -match '\b(dis|discord)\b') { $fieldReq = "dis" }
                            elseif ($qNorm -match '\b(tik\s*tok|tiktok|ttok)\b') { $fieldReq = "tiktok" }
                            elseif ($qNorm -match '\b(acc\s*phu|clone|acc\s*trung)\b') { $fieldReq = "acc phu" }
                        }
                        if ($fieldReq) {
                            $oneAns = Answer-ProfileFieldQuestion $tUid $fieldReq
                            if ($oneAns) {
                                $replyLines = @($oneAns)
                                Write-BridgeLog "[MW_PROFILE_FIELD] uid=$tUid field=$fieldReq -> $oneAns"
                            } else {
                                $replyLines = @("Không lấy được trường '$fieldReq' của UID $tUid.")
                            }
                        } else {
                            $replyLines = Invoke-MwProfileCheck $tUid
                            Write-BridgeLog "[MW_PROFILE] check_uid $tUid -> $($replyLines -join ' || ')"
                        }
                    }
                } elseif ($act -eq "check_alts") {
                    $tUid = Resolve-TargetUid $plan.target $roster $RecentPlayers
                    if (-not $tUid) {
                        if ($qNorm -match '\b(chu phong|anh minh|a minh|minhhh)\b' -or ($qNorm -match '\bminh\b' -and $q -notmatch '(?i)\bmình\b')) { $tUid = Get-ActiveOwnerUin }
                        elseif ($qNorm -match '\b(toi|minh|self)\b') { $tUid = $uin }
                        else { $replyLines = @("Khong tim thay nguoi choi '$($plan.target)' trong phong de check acc phu.") }
                    }
                    if ($tUid) {
                        $replyLines = @(Invoke-MwCheckAlts $tUid)
                        Write-BridgeLog "[MW_ALTS] check_alts $tUid -> $($replyLines[0])"
                    }
                } elseif ($act -eq "micwho") {
                    $nameMap = @{}
                    foreach ($en in ($roster -split '\|')) {
                        $epn = $en -split '=', 2
                        if ($epn.Length -eq 2 -and $epn[0] -match '^\d{5,}$') { $nameMap[(Normalize-MwUid $epn[0])] = $epn[1] }
                    }
                    $activeMic = New-Object System.Collections.Generic.List[string]
                    $idleMic   = New-Object System.Collections.Generic.List[string]
                    $vres = if ($script:HeadlessAiActive) { $null } else { Invoke-IpcEval $GetVoiceLua }
                    $vtxt = if ($vres -and $vres.ok -and $vres.result) { [string]$vres.result } else { "" }
                    if ($vtxt) {
                        foreach ($ve in ($vtxt -split '\|')) {
                            if (-not $ve) { continue }
                            $vp = $ve -split '=', 2
                            if ($vp.Length -ne 2) { continue }
                            $vu = Normalize-MwUid $vp[0]
                            $vv = 0
                            [void][int]::TryParse($vp[1].Trim(), [ref]$vv)
                            $vnm = if ($nameMap.ContainsKey($vu)) { $nameMap[$vu] } elseif ($RecentPlayers.ContainsKey($vu)) { $RecentPlayers[$vu] } else { $vu }
                            if ($vv -ge 2) { $activeMic.Add("$vnm($vu)") }
                            elseif ($vv -eq 1) { $idleMic.Add("$vnm($vu)") }
                        }
                    } else {
                        # Headless YouMe scan fallback via mw_voice_relay.exe / mw_voice.exe
                        $ymChM = Get-CurrentYouMeChannel
                        $vExeM = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_voice_relay.exe" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_voice_relay.exe" }
                        if (-not (Test-Path $vExeM)) { $vExeM = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_voice.exe" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_voice.exe" } }
                        if ($ymChM -and (Test-Path $vExeM)) {
                            $scanUidM = Get-MwSignedVoiceUin $ymChM "ai_scan" (Get-Random -Minimum 0 -Maximum 8)
                            $scanOutM = [MwAiVoiceRunner]::ScanChannel($vExeM, $ymChM, $scanUidM, 2, 8000)
                            if ($scanOutM) {
                                foreach ($lineM in ($scanOutM -split "`r?`n")) {
                                    if ($lineM -match '^SCAN\s+(\[.*\])$') {
                                        try {
                                            $sArrM = $Matches[1] | ConvertFrom-Json
                                            foreach ($sm in @($sArrM)) {
                                                if (-not $sm -or -not $sm.uid) { continue }
                                                $vu = Normalize-MwUid ([string]$sm.uid)
                                                if (-not ($vu -match '^\d{5,10}$')) { continue }
                                                $vuNum = [int64]$vu
                                                if ($vuNum -ge 1338000000 -and $vuNum -le 1339999999) { continue }
                                                $vnm = if ($nameMap.ContainsKey($vu)) { $nameMap[$vu] } elseif ($RecentPlayers.ContainsKey($vu)) { $RecentPlayers[$vu] } else { $vu }
                                                if ([int]$sm.mic -ge 1 -or [int]$sm.talk -ge 1) {
                                                    $activeMic.Add("$vnm($vu)")
                                                } else {
                                                    $idleMic.Add("$vnm($vu)")
                                                }
                                            }
                                        } catch {}
                                    }
                                }
                            }
                        }
                    }
                    $partsMic = New-Object System.Collections.Generic.List[string]
                    if ($activeMic.Count -gt 0) { $partsMic.Add("Đang mở mic ($($activeMic.Count)): " + ($activeMic -join ", ")) }
                    if ($idleMic.Count -gt 0)   { $partsMic.Add("Kênh mic đang im ($($idleMic.Count)): " + ($idleMic -join ", ")) }
                    if ($partsMic.Count -gt 0) {
                        $replyLines = @($partsMic -join " | ")
                    } else {
                        $pCntM = if ($roster) { ($roster -split '\|').Count } else { 0 }
                        $replyLines = @("Hiện chưa có ai mở mic trong phòng ($pCntM người).")
                    }
                    Write-BridgeLog "[MICWHO] active=$($activeMic -join ',') | idle=$($idleMic -join ',')"
                } elseif ($act -eq "chat_stats") {
                    $replyLines = @(Get-ChatStats)
                } elseif ($act -eq "guard_status") {
                    $st = if ($GuardEnabled) { "DANG BAT (chi khoa chat khi chui qua $GuardWarnLimit lan, khong kick/khoa loa/di chuyen)" } else { "DANG TAT" }
                    $replyLines = @("[Ve si AI] Trang thai: $st.")
                } elseif ($act -eq "anti_map_status") {
                    if ($script:HeadlessAiActive) {
                        $replyLines = @("Chế độ điện thoại/Headless không chạy Anti Chuyển Map Lua (chỉ có khi chơi trên MiniGameApp PC).")
                    } else {
                        $amR = Invoke-IpcCmd @{ cmd = "lua_eval"; code = "local on = (_G._mw_anti_map_v2_on ~= false) and (_G._mw_anti_link_on ~= false); local st = _G._mw_anti_map_stats or {total=0,kicked=0}; local ls = _G._mw_anti_link_stats or {total=0}; local wc = tonumber(_G._mw_anti_map_last_wraps or 0) or 0; return (on and 'ON' or 'OFF') .. '|' .. tostring(wc) .. '|' .. tostring(st.total or 0) .. '|' .. tostring(st.kicked or 0) .. '|' .. tostring(ls.total or 0)" }
                        $amRaw = if ($amR -and $amR.result) { [string]$amR.result } else { "" }
                        $amP = $amRaw -split '\|'
                        if ($amP.Count -ge 5) {
                            $stTxt = if ($amP[0] -eq "ON") { "ĐANG BẬT" } else { "ĐANG TẮT" }
                            $replyLines = @("Anti Chuyển Map v2: $stTxt ($($amP[1]) lớp hook | đã chặn $($amP[2]) gói map, $($amP[4]) gói nối phòng | tự đá $($amP[3]) kẻ kéo).")
                        } else {
                            $replyLines = @("Không đọc được trạng thái Anti Chuyển Map từ game.")
                        }
                    }
                } elseif ($act -eq "autokick_list") {
                    if ($AutoKickSet.Count -eq 0) { $replyLines = @("Danh sach autokick dang trong.") }
                    else { $replyLines = @("Dang autokick: " + (($AutoKickSet | ForEach-Object { $_ }) -join ", ")) }
                } elseif ($act -eq "scan_rooms") {
                    $sM = if ($plan.arg) { [string]$plan.arg } else { "both" }
                    $sF = if ($plan.arg2) { [string]$plan.arg2 } else { "" }
                    $replyLines = Invoke-ScanOpenRooms $sM $sF
                    Write-BridgeLog "[SCAN_ROOMS] mode=$sM filter=$sF -> $($replyLines[0])"
                } elseif ($act -eq "role_guide") {
                    $replyLines = Get-RoleGuideLines $plan.arg $uin
                } elseif ($act -eq "role_list") {
                    $replyLines = Get-RoleListSummary
                } elseif ($act -eq "role_check") {
                    $cTgt = if ($plan.target -and $plan.target -notin @("0","toi","self","t","em","cua toi")) { Resolve-TargetUid $plan.target $roster $RecentPlayers } else { $uin }
                    if (-not $cTgt) {
                        $replyLines = @("Không tìm thấy người chơi '$($plan.target)' để xem quyền.")
                    } else {
                        $cRole = Get-UserRole $cTgt
                        $cLbl = $script:RoleLabels[$cRole]
                        $cNick = if ($RecentPlayers.ContainsKey($cTgt)) { [string]$RecentPlayers[$cTgt] } else { "UID $cTgt" }
                        $gTip = switch ($cRole) {
                            "owner" { "Toàn quyền 100% + cấp/gỡ role" }
                            "admin" { "Toàn bộ lệnh MOD + kick/khóa chat/khóa mic/phạt (trừ Chủ phòng & cấp trên)" }
                            "mod"   { "Toàn bộ lệnh VIP + nhạc + thời tiết/kéo/spawn/biến hình" }
                            "vip"   { "Mọi lệnh Khách + mở nhạc + tự buff/bay/bất tử/size/skin" }
                            default { "Hỏi đáp + tra mạng + check hồ sơ/IG/Discord + xem mic" }
                        }
                        $replyLines = @("[QUYỀN] $cNick ($cTgt): bậc $cLbl — $gTip. Gõ /AI lenh $cRole để xem cú pháp.")
                    }
                } elseif ($act -eq "role_set") {
                    if (-not (Test-IsOwnerUin $uin)) {
                        Write-BridgeLog "[DENY] $uin tried role_set"
                        $replyLines = @("Chỉ Chủ phòng mới được cấp hoặc gỡ role.")
                    } else {
                        $rNorm = Normalize-RoleName $plan.arg
                        $tUid = Resolve-TargetUid $plan.target $roster $RecentPlayers
                        if (-not $rNorm -or $rNorm -eq "guest") {
                            $replyLines = @("Role không hợp lệ. Chọn một trong 3 bậc: vip, mod, admin.")
                        } elseif (-not $tUid) {
                            $replyLines = @("Không tìm thấy người chơi '$($plan.target)' (nhập đúng tên trong phòng hoặc UID).")
                        } elseif (Test-IsOwnerUin $tUid) {
                            $replyLines = @("$(Get-OwnerDisplayName) vốn là Chủ phòng cấp cao nhất rồi nha~")
                        } else {
                            $tNick = if ($RecentPlayers.ContainsKey($tUid)) { [string]$RecentPlayers[$tUid] } else { $plan.target }
                            $okSet = Set-UserRole $tUid $rNorm $tNick $uin
                            if ($okSet) {
                                $lbl = $script:RoleLabels[$rNorm]
                                Write-BridgeLog "[ROLE] SET $tNick ($tUid) -> $rNorm by $uin"
                                $replyLines = @(
                                    "Em đã cấp role $lbl cho $tNick ($tUid) cho $(Get-OwnerDisplayName) rồi nha~",
                                    "[$tNick] Gõ /AI huong dan hoặc /AI lenh $rNorm để xem các lệnh bậc $lbl bạn dùng được."
                                )
                            } else {
                                $replyLines = @("Không thể cấp role cho mục tiêu này.")
                            }
                        }
                    }
                } elseif ($act -eq "role_del") {
                    if (-not (Test-IsOwnerUin $uin)) {
                        Write-BridgeLog "[DENY] $uin tried role_del"
                        $replyLines = @("Chỉ Chủ phòng mới được gỡ role.")
                    } else {
                        $tUid = Resolve-TargetUid $plan.target $roster $RecentPlayers
                        if (-not $tUid) {
                            # Thu tim ngay trong danh sach UserRoles theo ten luu
                            $qLowT = (Remove-Diacritics $plan.target.ToLower()).Trim()
                            foreach ($kv in $script:UserRoles.GetEnumerator()) {
                                $nk = (Remove-Diacritics ([string]$kv.Value.nick).ToLower())
                                if ($nk -and $nk.Contains($qLowT)) { $tUid = $kv.Key; break }
                            }
                        }
                        if ($tUid -and (Remove-UserRole $tUid)) {
                            $tNick = if ($RecentPlayers.ContainsKey($tUid)) { [string]$RecentPlayers[$tUid] } else { "UID $tUid" }
                            Write-BridgeLog "[ROLE] DEL $tNick ($tUid) by $uin"
                            $replyLines = @("Em đã gỡ role của $tNick ($tUid) về lại Khách rồi nha $(Get-OwnerDisplayName)~")
                        } else {
                            $replyLines = @("Không thấy '$($plan.target)' trong danh sách đang giữ role.")
                        }
                    }
                } elseif ($act -eq "role_clear") {
                    if (-not (Test-IsOwnerUin $uin)) {
                        $replyLines = @("Chỉ Chủ phòng mới được xóa toàn bộ role.")
                    } else {
                        $cntOld = $script:UserRoles.Count
                        $script:UserRoles.Clear()
                        Save-AiRoles
                        Write-BridgeLog "[ROLE] CLEAR ALL ($cntOld) by $uin"
                        $replyLines = @("Em đã gỡ toàn bộ $cntOld role về lại Khách cho $(Get-OwnerDisplayName) rồi ạ~")
                    }
                } elseif ($AdminActions -contains $act) {
                    $callerRoleNow = Get-UserRole $uin
                    $candTgtCheck = if ($plan.target -and $plan.target -notin @("0","all","others") -and $plan.target -notmatch '^\d{5,}$') {
                        $rTmp = Resolve-TargetUid $plan.target $roster $RecentPlayers
                        if ($rTmp) { $rTmp } else { $plan.target }
                    } else { [string]$plan.target }
                    if (-not (Test-CanUseAction $uin $act)) {
                        Write-BridgeLog "[DENY] $uin (role=$callerRoleNow) tried $act"
                        $replyLines = @("Bậc $($script:RoleLabels[$callerRoleNow]) chưa có quyền dùng lệnh '$act'. Gõ /AI huong dan để xem lệnh được phép.")
                    } elseif (-not (Test-CanTargetUid $uin $candTgtCheck $act)) {
                        Write-BridgeLog "[DENY-TARGET] $uin (role=$callerRoleNow) tried $act on $candTgtCheck"
                        $replyLines = @("Không thể dùng lệnh '$act' lên Chủ phòng, người cùng/cao bậc role hơn, hoặc diện rộng toàn phòng.")
                    } elseif ($act -eq "guard_on") {
                        $GuardEnabled = $true
                        $GuardMode = "mute"
                        $replyLines = @("Em bật bảo vệ phòng cho $(Get-OwnerDisplayName) rồi nha~")
                        Write-BridgeLog "[GUARD] ON mode=mute (chat-only >$GuardWarnLimit)"
                    } elseif ($act -eq "guard_off") {
                        $GuardEnabled = $false
                        $replyLines = @("Em tắt bảo vệ phòng cho $(Get-OwnerDisplayName) rồi ạ~")
                        Write-BridgeLog "[GUARD] OFF"
                    } elseif ($act -eq "antimic_on") {
                        $script:HeadlessAntiMicOn = $true
                        Sync-HeadlessAntiMicGuard
                        $replyLines = @("Em đã bật Anti-Mic tự động cho $(Get-OwnerDisplayName) rồi nha~ Phát hiện ai nghe lén là em đá khỏi kênh mic liền!")
                        Write-BridgeLog "[HEADLESS-ANTIMIC] Enabled by /AI"
                    } elseif ($act -eq "antimic_off") {
                        $script:HeadlessAntiMicOn = $false
                        [MwHeadlessAntiMicGuard]::Stop()
                        $script:HeadlessAntiMicSuspects.Clear()
                        $replyLines = @("Em tạm tắt Anti-Mic tự động cho $(Get-OwnerDisplayName) rồi ạ~")
                        Write-BridgeLog "[HEADLESS-ANTIMIC] Disabled by /AI"
                    } elseif ($act -eq "antimic_status") {
                        $amRun = [MwHeadlessAntiMicGuard]::IsAlive()
                        $amKicks = [MwHeadlessAntiMicGuard]::GetKickTotal()
                        $amSt = if ($script:HeadlessAntiMicOn) { if ($amRun) { "ĐANG BẬT (đang canh mic, đã đá $amKicks nghe lén)" } else { "ĐANG BẬT (chờ vào phòng)" } } else { "ĐANG TẮT" }
                        $replyLines = @("[Anti-Mic AI] Trạng thái: $amSt. Bật/tắt: /AI bat antimic | /AI tat antimic.")
                    } elseif ($act -eq "anti_map_on") {
                        if ($script:HeadlessAiActive) {
                            $execFailed = $true
                            $replyLines = @("Chế độ điện thoại/Headless không chạy Anti Chuyển Map Lua (chỉ dùng khi chơi trên MiniGameApp PC).")
                        } else {
                            $amR = Invoke-IpcCmd @{ cmd = "lua_eval"; code = "_G._mw_anti_map_v2_on = true; _G._mw_anti_link_on = true; local c = _G._mw_anti_map_v2_ensure and _G._mw_anti_map_v2_ensure() or 0; return tostring(c)" }
                            $wc = if ($amR -and $amR.result) { [string]$amR.result } else { "68" }
                            $replyLines = @("Em bật Anti Chuyển Map v2 ($wc lớp chặn, tự đá kẻ kéo map) bảo vệ $(Get-OwnerDisplayName) rồi nha~")
                            Write-BridgeLog "[ANTI-MAP] ON wraps=$wc"
                        }
                    } elseif ($act -eq "anti_map_off") {
                        if ($script:HeadlessAiActive) {
                            $execFailed = $true
                            $replyLines = @("Chế độ điện thoại/Headless không chạy Anti Chuyển Map Lua (chỉ dùng khi chơi trên MiniGameApp PC).")
                        } else {
                            $null = Invoke-IpcCmd @{ cmd = "lua_eval"; code = "_G._mw_anti_map_v2_on = false; _G._mw_anti_link_on = false; if type(_G._msr_taskblock) == 'table' then _G._msr_taskblock[10112] = nil end; return 'off'" }
                            $replyLines = @("Em tạm tắt Anti Chuyển Map v2 cho $(Get-OwnerDisplayName) rồi ạ~")
                            Write-BridgeLog "[ANTI-MAP] OFF"
                        }
                    } elseif ($act -eq "chatma") {
                        $cmRaw = if ($plan.arg) { [string]$plan.arg } else { "" }
                        $cmMsg = Invoke-AiChatma $cmRaw $roster $RecentPlayers
                        $replyLines = @($cmMsg)
                        Write-BridgeLog "[AI-CHATMA] raw='$cmRaw' -> $cmMsg"
                    } elseif ($act -eq "chat_bridge_start") {
                        $cbRaw = if ($plan.arg) { [string]$plan.arg } elseif ($plan.target -and $plan.target -ne "0") { [string]$plan.target } else { "" }
                        $cbSpoof = if ($plan.arg2) { [string]$plan.arg2 } else { "" }
                        $cbNorm = (Remove-Diacritics $cbRaw.ToLower()).Trim()
                        if ($cbNorm -and ($cbNorm -notmatch '\d{5,}') -and ($cbNorm -match '\bphong\b|\b(?:dong\s+(?:nguoi|nhat)|co\s*nguoi|san\s*nguoi|ngau\s*nhien|bat\s*ky|tu\s*tim|random)\b|\b(?:map\s+)?(?:tro\s*chuyen|tam\s*su|tim\s*ny|to\s*tinh|dam\s*cuoi)\b|\bmap\s+(?:hat|karaoke|chill|ny|cuoi|dong(?:\s*nguoi|\s*nhat)?)\b')) {
                            $cbMode = if ($cbNorm -match '\bhat\b|karaoke') { "hat" } elseif ($cbNorm -match '\b(?:tro\s*chuyen|tam\s*su|chill)\b') { "chat" } elseif ($cbNorm -match '\b(?:dam\s*cuoi|cuoi)\b') { "cuoi" } elseif ($cbNorm -match '\b(?:tim\s*ny|to\s*tinh|ny)\b') { "ny" } else { "both" }
                            $cbCnt = if ($cbNorm -match '\b([2-4])\b') { [int]$Matches[1] } else { 1 }
                            $cbMsg = Invoke-FindBusyRoomAndConnect $cbMode "chat" $cbCnt $roster $RecentPlayers
                        } else {
                            $cbMsg = Start-AiChatBridge $cbRaw $cbSpoof $roster $RecentPlayers
                        }
                        $replyLines = @($cbMsg)
                        Write-BridgeLog "[AI-CHATBRIDGE] start raw='$cbRaw' spoof='$cbSpoof' -> $cbMsg"
                    } elseif ($act -eq "chat_bridge_stop") {
                        $cbOnly = if ($plan.arg) { [string]$plan.arg } else { "" }
                        $cbMsg = Stop-AiChatBridge $false $cbOnly
                        $replyLines = @($cbMsg)
                        Write-BridgeLog "[AI-CHATBRIDGE] stop only='$cbOnly' -> $cbMsg"
                    } elseif ($act -eq "chat_bridge_status") {
                        $cbMsg = Get-AiChatBridgeStatus
                        $replyLines = @($cbMsg)
                        Write-BridgeLog "[AI-CHATBRIDGE] status -> $cbMsg"
                    } elseif ($act -eq "mic_speak_only") {
                        $spRaw = if ($plan.arg) { [string]$plan.arg } elseif ($plan.target -and $plan.target -ne "0") { [string]$plan.target } else { "" }
                        $spFlag = if ($plan.arg2) { [string]$plan.arg2 } else { "" }
                        $spNorm = (Remove-Diacritics $spRaw.ToLower()).Trim()
                        if ($spNorm -and ($spNorm -notmatch '\d{5,}') -and ($spNorm -match '\bphong\b|\b(?:dong\s+(?:nguoi|nhat)|co\s*nguoi|san\s*nguoi|ngau\s*nhien|bat\s*ky|tu\s*tim|random)\b|\b(?:map\s+)?(?:tro\s*chuyen|tam\s*su|tim\s*ny|to\s*tinh|dam\s*cuoi)\b|\bmap\s+(?:hat|karaoke|chill|ny|cuoi|dong(?:\s*nguoi|\s*nhat)?)\b')) {
                            $spMode = if ($spNorm -match '\bhat\b|karaoke') { "hat" } elseif ($spNorm -match '\b(?:tro\s*chuyen|tam\s*su|chill)\b') { "chat" } elseif ($spNorm -match '\b(?:dam\s*cuoi|cuoi)\b') { "cuoi" } elseif ($spNorm -match '\b(?:tim\s*ny|to\s*tinh|ny)\b') { "ny" } else { "both" }
                            $spCnt = if ($spNorm -match '\b([2-4])\b') { [int]$Matches[1] } else { 1 }
                            $spMsg = Invoke-FindBusyRoomAndConnect $spMode "mic_speak" $spCnt $roster $RecentPlayers
                        } else {
                            $spMsg = Start-AiMicBridge $spRaw $spFlag $roster $RecentPlayers $false $false $false $true
                        }
                        $replyLines = @($spMsg)
                        Write-BridgeLog "[AI-SPEAK-ONLY] start raw='$spRaw' flag='$spFlag' -> $spMsg"
                    } elseif ($act -eq "mic_listen_only") {
                        $loRaw = if ($plan.arg) { [string]$plan.arg } elseif ($plan.target -and $plan.target -ne "0") { [string]$plan.target } else { "" }
                        $loFlag = if ($plan.arg2) { [string]$plan.arg2 } else { "" }
                        $loNorm = (Remove-Diacritics $loRaw.ToLower()).Trim()
                        if ($loNorm -and ($loNorm -notmatch '\d{5,}') -and ($loNorm -match '\bphong\b|\b(?:dong\s+(?:nguoi|nhat)|co\s*nguoi|san\s*nguoi|ngau\s*nhien|bat\s*ky|tu\s*tim|random)\b|\b(?:map\s+)?(?:tro\s*chuyen|tam\s*su|tim\s*ny|to\s*tinh|dam\s*cuoi)\b|\bmap\s+(?:hat|karaoke|chill|ny|cuoi|dong(?:\s*nguoi|\s*nhat)?)\b')) {
                            $loMode = if ($loNorm -match '\bhat\b|karaoke') { "hat" } elseif ($loNorm -match '\b(?:tro\s*chuyen|tam\s*su|chill)\b') { "chat" } elseif ($loNorm -match '\b(?:dam\s*cuoi|cuoi)\b') { "cuoi" } elseif ($loNorm -match '\b(?:tim\s*ny|to\s*tinh|ny)\b') { "ny" } else { "both" }
                            $loCnt = if ($loNorm -match '\b([2-4])\b') { [int]$Matches[1] } else { 1 }
                            $loMsg = Invoke-FindBusyRoomAndConnect $loMode "mic_listen" $loCnt $roster $RecentPlayers
                        } else {
                            $loMsg = Start-AiMicBridge $loRaw $loFlag $roster $RecentPlayers $false $true $false
                        }
                        $replyLines = @($loMsg)
                        Write-BridgeLog "[AI-LISTEN-ONLY] start raw='$loRaw' flag='$loFlag' -> $loMsg"
                    } elseif ($act -eq "mic_listen_private") {
                        $lpRaw = if ($plan.arg) { [string]$plan.arg } elseif ($plan.target -and $plan.target -ne "0") { [string]$plan.target } else { "" }
                        $lpMsg = Start-AiMicBridge $lpRaw "" $roster $RecentPlayers $false $true $true
                        $replyLines = @($lpMsg)
                        Write-BridgeLog "[AI-LISTEN-PRIV] start raw='$lpRaw' -> $lpMsg"
                    } elseif ($act -eq "mic_bridge_start") {
                        $mbRaw = if ($plan.arg) { [string]$plan.arg } elseif ($plan.target -and $plan.target -ne "0") { [string]$plan.target } else { "" }
                        $mbSpoof = if ($plan.arg2) { [string]$plan.arg2 } else { "" }
                        $mbNorm = (Remove-Diacritics $mbRaw.ToLower()).Trim()
                        if ($mbNorm -and ($mbNorm -notmatch '\d{5,}') -and ($mbNorm -match '\bphong\b|\b(?:dong\s+(?:nguoi|nhat)|co\s*nguoi|san\s*nguoi|ngau\s*nhien|bat\s*ky|tu\s*tim|random)\b|\b(?:map\s+)?(?:tro\s*chuyen|tam\s*su|tim\s*ny|to\s*tinh|dam\s*cuoi)\b|\bmap\s+(?:hat|karaoke|chill|ny|cuoi|dong(?:\s*nguoi|\s*nhat)?)\b')) {
                            $mbMode = if ($mbNorm -match '\bhat\b|karaoke') { "hat" } elseif ($mbNorm -match '\b(?:tro\s*chuyen|tam\s*su|chill)\b') { "chat" } elseif ($mbNorm -match '\b(?:dam\s*cuoi|cuoi)\b') { "cuoi" } elseif ($mbNorm -match '\b(?:tim\s*ny|to\s*tinh|ny)\b') { "ny" } else { "both" }
                            $mbCnt = if ($mbNorm -match '\b([2-4])\b') { [int]$Matches[1] } else { 1 }
                            $mbMsg = Invoke-FindBusyRoomAndConnect $mbMode "mic" $mbCnt $roster $RecentPlayers
                        } else {
                            $mbMsg = Start-AiMicBridge $mbRaw $mbSpoof $roster $RecentPlayers $false
                        }
                        $replyLines = @($mbMsg)
                        Write-BridgeLog "[AI-MICBRIDGE] start raw='$mbRaw' spoof='$mbSpoof' -> $mbMsg"
                    } elseif ($act -eq "mic_chat_bridge_start") {
                        $mcRaw = if ($plan.arg) { [string]$plan.arg } elseif ($plan.target -and $plan.target -ne "0") { [string]$plan.target } else { "" }
                        $mcNorm = (Remove-Diacritics $mcRaw.ToLower()).Trim()
                        if ($mcNorm -and ($mcNorm -notmatch '\d{5,}') -and ($mcNorm -match '\bphong\b|\b(?:dong\s+(?:nguoi|nhat)|co\s*nguoi|san\s*nguoi|ngau\s*nhien|bat\s*ky|tu\s*tim|random)\b|\b(?:map\s+)?(?:tro\s*chuyen|tam\s*su|tim\s*ny|to\s*tinh|dam\s*cuoi)\b|\bmap\s+(?:hat|karaoke|chill|ny|cuoi|dong(?:\s*nguoi|\s*nhat)?)\b')) {
                            $mcMode = if ($mcNorm -match '\bhat\b|karaoke') { "hat" } elseif ($mcNorm -match '\b(?:tro\s*chuyen|tam\s*su|chill)\b') { "chat" } elseif ($mcNorm -match '\b(?:dam\s*cuoi|cuoi)\b') { "cuoi" } elseif ($mcNorm -match '\b(?:tim\s*ny|to\s*tinh|ny)\b') { "ny" } else { "both" }
                            $mcCnt = if ($mcNorm -match '\b([2-4])\b') { [int]$Matches[1] } else { 1 }
                            $mcMsg = Invoke-FindBusyRoomAndConnect $mcMode "both" $mcCnt $roster $RecentPlayers
                        } else {
                            $mcMsg = Start-AiMicBridge $mcRaw "" $roster $RecentPlayers $true
                        }
                        $replyLines = @($mcMsg)
                        Write-BridgeLog "[AI-MIC+CHAT-BRIDGE] start raw='$mcRaw' -> $mcMsg"
                    } elseif ($act -eq "mic_bridge_stop") {
                        $mbOnly = if ($plan.arg) { [string]$plan.arg } else { "" }
                        $mbMsg = Stop-AiMicBridge $mbOnly
                        $replyLines = @($mbMsg)
                        Write-BridgeLog "[AI-MICBRIDGE] stop only='$mbOnly' -> $mbMsg"
                    } elseif ($act -eq "mic_bridge_status") {
                        $mbMsg = Get-AiMicBridgeStatus
                        $replyLines = @($mbMsg)
                        Write-BridgeLog "[AI-MICBRIDGE] status -> $mbMsg"
                    } elseif ($act -eq "connect_full_room") {
                        $cfM = if ($plan.arg) { [string]$plan.arg } else { "both" }
                        $cfMsg = Start-AiConnectFullRoom $cfM $true $roster $RecentPlayers
                        $replyLines = @($cfMsg)
                        Write-BridgeLog "[AI-CONNECT-FULL] mode=$cfM -> $cfMsg"
                    } elseif ($act -eq "find_connect_busy") {
                        $fcParts = @(([string]$plan.arg) -split '\|')
                        $fcM = if ($fcParts.Count -ge 1 -and $fcParts[0]) { $fcParts[0] } else { "both" }
                        $fcK = if ($fcParts.Count -ge 2 -and $fcParts[1]) { $fcParts[1] } else { "chat" }
                        $fcN = if ($fcParts.Count -ge 3 -and $fcParts[2] -match '^\d+$') { [int]$fcParts[2] } else { 1 }
                        $fcMsg = Invoke-FindBusyRoomAndConnect $fcM $fcK $fcN $roster $RecentPlayers
                        $replyLines = @($fcMsg)
                        Write-BridgeLog "[AI-FIND-CONNECT] mode=$fcM kind=$fcK cnt=$fcN -> $fcMsg"
                    } elseif ($act -eq "botmic_stop") {
                        $qStopNorm = (Remove-Diacritics ([string]$q).ToLower()).Trim()
                        $isStopAll = ($plan.arg -eq "both") -or ($qStopNorm -match '^(?:tat|ngat|dung|off|stop)(?:\s+(?:all|het|toan\s*bo|tat\s*ca|mic|nhac|chat|noi))?$')
                        $stopped = Stop-AiBotmic
                        $stoppedC = if ($isStopAll) { Stop-AiBotchat } else { $false }
                        $stoppedAtk = if ($isStopAll) { Stop-No1001SwarmAttack "both" } else { 0 }
                        $stoppedBridgeC = $false
                        if ($isStopAll) {
                            $hadBridge = ($script:AiChatBridgeOn -or [MwAiChatHub]::CountAlive() -gt 0 -or ($script:AiActiveWatch -and $script:AiActiveWatch.mode -eq "noichat"))
                            $null = Stop-AiChatBridge $false ""
                            $stoppedBridgeC = $hadBridge
                        }
                        $stoppedM = 0
                        if ($isStopAll) {
                            $stoppedM = Stop-AllAiMusic
                        }
                        $orphanKilled = 0
                        if ($isStopAll) {
                            $guardPidNow = [MwHeadlessAntiMicGuard]::GetPid()
                            foreach ($op in @(Get-CimInstance Win32_Process -Filter "Name='mw_voice.exe' OR Name='mw_voice_relay.exe'" -ErrorAction SilentlyContinue)) {
                                if ($guardPidNow -gt 0 -and $op.ProcessId -eq $guardPidNow) { continue }
                                if ($op.CommandLine -and $op.CommandLine -like '*--guard*') { continue }
                                try { Stop-Process -Id $op.ProcessId -Force -ErrorAction SilentlyContinue; $orphanKilled++ } catch {}
                            }
                        }
                        $anySt = ($stopped -or $stoppedC -or $stoppedBridgeC -or $stoppedM -gt 0 -or $orphanKilled -gt 0)
                        $replyLines = @(if ($anySt) { "Em đã tắt sạch toàn bộ nối mic, loa tổng, nghe 1 chiều, nối chat và nhạc cho $(Get-OwnerDisplayName) rồi nha~" } else { "Hiện không có phiên mic, nối chat hay nhạc nào đang chạy ạ~" })
                        Write-BridgeLog "[AI-BOTMIC] stop=$stopped stopChat=$stoppedC stopBridgeChat=$stoppedBridgeC stopMusic=$stoppedM orphan=$orphanKilled all=$isStopAll"
                    } elseif ($act -eq "botmic_de") {
                        $bmT = if ($plan.arg) { [string]$plan.arg } elseif ($plan.target -and $plan.target -ne "0") { [string]$plan.target } else { "here" }
                        $bmS = if ($plan.arg2) { [string]$plan.arg2 } else { "" }
                        $bmIsDe = ($plan.reply -ne "normal")
                        $bmMsg = Start-AiBotmic $bmT $bmS $bmIsDe $roster $RecentPlayers
                        $replyLines = @($bmMsg)
                        Write-BridgeLog "[AI-BOTMIC] tgt=$bmT spoof=$bmS de=$bmIsDe -> $bmMsg"
                    } elseif ($act -eq "botchat_stop") {
                        $stopped = Stop-AiBotchat
                        $replyLines = @(if ($stopped) { "Em tắt bot đọc chat cho $(Get-OwnerDisplayName) rồi nha~" } else { "Hiện không có phiên bot đọc chat nào của AI đang chạy ạ~" })
                        Write-BridgeLog "[AI-BOTCHAT] stop=$stopped"
                    } elseif ($act -eq "botchat_de") {
                        $bcT = if ($plan.arg) { [string]$plan.arg } elseif ($plan.target -and $plan.target -ne "0") { [string]$plan.target } else { "here" }
                        $bcS = if ($plan.arg2) { [string]$plan.arg2 } else { "" }
                        $bcAllowSpawn = ($plan.reply -eq "spawn")
                        $bcMsg = Start-AiBotchat $bcT $bcS $true $bcAllowSpawn $roster $RecentPlayers $false
                        $replyLines = @($bcMsg)
                        Write-BridgeLog "[AI-BOTCHAT] tgt=$bcT spoof=$bcS spawn=$bcAllowSpawn -> $bcMsg"
                    } elseif ($act -eq "say") {
                        $replyLines = @(if ($plan.arg) { $plan.arg } else { $plan.reply })
                    } elseif ($act -in @("botlag","crashmap")) {
                        $atkRes = Invoke-No1001SwarmAttack "botlag" ([string]$plan.target) ([string]$plan.arg) ([string]$plan.arg2) $roster $RecentPlayers
                        if ($atkRes -match 'thất bại|Thiếu|Chưa xác định|không hỗ trợ') { $execFailed = $true }
                        $replyLines = @($atkRes)
                        Write-BridgeLog "[BOTLAG] $atkRes"
                    } elseif ($act -eq "stoplag") {
                        $stopWhich = if ($plan.arg -eq "xoanguoi" -or $plan.target -eq "xoanguoi") { "xoanguoi" } elseif ($plan.arg -eq "botlag" -or $plan.target -eq "botlag") { "botlag" } else { "both" }
                        $sc = Stop-No1001SwarmAttack $stopWhich
                        $replyLines = @("Đã dừng bot lag / xóa người ($sc tiến trình).")
                        Write-BridgeLog "[STOPLAG] which=$stopWhich stopped=$sc"
                    } elseif ($act -eq "xoanguoi") {
                        $xRes = Invoke-No1001SwarmAttack "xoanguoi" ([string]$plan.target) ([string]$plan.arg) ([string]$plan.arg2) $roster $RecentPlayers
                        if ($xRes -match 'thất bại|Thiếu|Chưa xác định|không hỗ trợ') { $execFailed = $true }
                        $replyLines = @($xRes)
                        Write-BridgeLog "[XOANGUOI] $xRes"
                    } elseif ($act -eq "toichuphong") {
                        $script:RoleOverride = $true
                        $script:IsHost = $true
                        $replyLines = @("Đã bật quyền chủ phòng thành công.")
                        Write-BridgeLog "[ROLE] override=host (manual)"
                    } elseif ($act -eq "toikhach") {
                        $script:RoleOverride = $false
                        $script:IsHost = $false
                        $replyLines = @("Đã tắt quyền quản trị thành công.")
                        Write-BridgeLog "[ROLE] override=guest (manual)"
                    } elseif ($act -in @("miclock","micunlock")) {
                        $mode = if ($act -eq "miclock") { "mute_mic" } else { "open_mic" }
                        $kSecM = if ($plan.arg -match '^\d{2,4}$') { [int]$plan.arg } else { 3600 }
                        if (-not $script:MicTargets) { $script:MicTargets = @{} }
                        $spec = if ($plan.target) { ([string]$plan.target).Trim() } else { "" }
                        $specNorm = ((Remove-Diacritics $spec).ToLower() -replace '\s+', ' ').Trim()
                        $rosterAll = @()
                        $rosterSrcM = ""
                        if (-not $script:HeadlessAiActive) {
                            $rkM2 = Invoke-IpcEval $GetRosterLua
                            if ($rkM2 -and $rkM2.ok -and $rkM2.result) { $rosterSrcM = [string]$rkM2.result }
                        }
                        if (-not $rosterSrcM -and $roster) { $rosterSrcM = [string]$roster }
                        if ($rosterSrcM) {
                            foreach ($entryM2 in ($rosterSrcM -split '\|')) {
                                $epM2 = $entryM2 -split '=', 2
                                if ($epM2.Length -eq 2 -and $epM2[0] -match '^\d{5,}$') {
                                    $nuM2 = Normalize-MwUid $epM2[0]
                                    if ($nuM2 -and (-not (Test-IsOwnerUin $nuM2))) { $rosterAll += ,@($nuM2, $epM2[1]) }
                                }
                            }
                        }
                        $victims = New-Object System.Collections.Generic.List[string]
                        $scopeTxt = ""
                        $micErr = $null
                        if ($specNorm -in @("dangnoi","dang noi","dang mo mic","ai dang noi")) {
                            $vrM = if ($script:HeadlessAiActive) { $null } else { Invoke-IpcEval $GetVoiceLua }
                            if ($vrM -and $vrM.ok -and $vrM.result) {
                                foreach ($veM in ([string]$vrM.result -split '\|')) {
                                    $vpM = $veM -split '=', 2
                                    if ($vpM.Length -eq 2) {
                                        $vvM = 0
                                        [void][int]::TryParse($vpM[1].Trim(), [ref]$vvM)
                                        if ($vvM -ne 0) {
                                            $vuM = Normalize-MwUid $vpM[0]
                                            if ((-not (Test-IsOwnerUin $vuM)) -and (-not $victims.Contains($vuM))) { $victims.Add($vuM) }
                                        }
                                    }
                                }
                            } else {
                                $ymChScan = Get-CurrentYouMeChannel
                                $vExeScan = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_voice_relay.exe" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_voice_relay.exe" }
                                if (-not (Test-Path $vExeScan)) { $vExeScan = if ($script:BridgeDir) { Join-Path $script:BridgeDir "mw_voice.exe" } else { "C:\Users\PC\Desktop\mw_bot_cpp\mw_voice.exe" } }
                                if ($ymChScan -and (Test-Path $vExeScan)) {
                                    $scanUidS = Get-MwSignedVoiceUin $ymChScan "ai_scan" (Get-Random -Minimum 0 -Maximum 8)
                                    $scanOutS = [MwAiVoiceRunner]::ScanChannel($vExeScan, $ymChScan, $scanUidS, 2, 8000)
                                    if ($scanOutS) {
                                        foreach ($lineS in ($scanOutS -split "`r?`n")) {
                                            if ($lineS -match '^SCAN\s+(\[.*\])$') {
                                                try {
                                                    foreach ($smS in @($Matches[1] | ConvertFrom-Json)) {
                                                        if (-not $smS -or -not $smS.uid) { continue }
                                                        if ([int]$smS.mic -lt 1 -and [int]$smS.talk -lt 1) { continue }
                                                        $vuS = Normalize-MwUid ([string]$smS.uid)
                                                        if (-not ($vuS -match '^\d{5,10}$')) { continue }
                                                        $vuSNum = [int64]$vuS
                                                        if ($vuSNum -ge 1338000000 -and $vuSNum -le 1339999999) { continue }
                                                        if ((-not (Test-IsOwnerUin $vuS)) -and (-not $victims.Contains($vuS))) { $victims.Add($vuS) }
                                                    }
                                                } catch {}
                                            }
                                        }
                                    }
                                }
                            }
                            $scopeTxt = "nguoi dang mo mic"
                            if ($victims.Count -eq 0) { $micErr = "Khong co ai dang mo mic de thuc hien." }
                        } elseif ($spec -match '^\d{5,}$') {
                            $uT = Normalize-MwUid $spec
                            if (-not (Test-IsOwnerUin $uT)) { $victims.Add($uT) }
                            $scopeTxt = "UID $uT"
                            if ($victims.Count -eq 0) { $micErr = "Khong ap dung khoa/mo mic len chu phong." }
                        } elseif (-not $spec -or $specNorm -in @("all","others","0","ca phong","tat ca","moi nguoi")) {
                            foreach ($pair in $rosterAll) { $victims.Add([string]$pair[0]) }
                            if ($act -eq "miclock") {
                                $script:MicLockAll = $true
                                $script:HeadlessMicLockCh = Get-CurrentYouMeChannel
                            } else {
                                $script:MicLockAll = $false
                                $script:MicTargets = @{}
                                $script:HeadlessMicLockedUids.Clear()
                            }
                            $scopeTxt = "ca phong"
                        } else {
                            $cleanSpec = Strip-TargetFillers $spec
                            $rUidM = Resolve-TargetUid $cleanSpec $roster $RecentPlayers
                            if ($rUidM -and (-not (Test-IsOwnerUin $rUidM))) {
                                $victims.Add($rUidM)
                            }
                            $scopeTxt = "ten '$cleanSpec'"
                            if ($victims.Count -eq 0) { $micErr = "Khong tim thay '$cleanSpec' trong phong de khoa/mo mic." }
                        }
                        if ($micErr) {
                            $execFailed = $true
                            $replyLines = @($micErr)
                            Write-BridgeLog "[MICLOCK] $act skip ($scopeTxt): $micErr"
                        } else {
                            if ($scopeTxt -ne "ca phong") {
                                if ($act -eq "miclock") {
                                    foreach ($uV in $victims) { $script:MicTargets[$uV] = $true }
                                } else {
                                    foreach ($uV in $victims) {
                                        if ($script:MicTargets.ContainsKey($uV)) { $script:MicTargets.Remove($uV) }
                                        [void]$script:HeadlessMicLockedUids.Remove($uV)
                                    }
                                }
                            }
                            $cntM = 0
                            $lastMicOut = ""
                            $pcOkMap = @{}
                            if ((-not $script:HeadlessAiActive) -and $script:IsHost) {
                                foreach ($uV in $victims) {
                                    $pcOut = Invoke-MwSendMode $mode $uV
                                    $pcOkMap[$uV] = ($pcOut -like "OK_*")
                                }
                            }
                            $ymResMap = Invoke-HeadlessVoiceCtrlBatch $mode ($victims.ToArray()) $kSecM
                            foreach ($uV in $victims) {
                                $yOut = if ($ymResMap.ContainsKey($uV)) { [string]$ymResMap[$uV] } else { "" }
                                $okThis = ($yOut -like "OK_*") -or ($pcOkMap.ContainsKey($uV) -and $pcOkMap[$uV])
                                if ($yOut) { $lastMicOut = $yOut }
                                if ($okThis) {
                                    $cntM++
                                    if ($act -eq "miclock") { [void]$script:HeadlessMicLockedUids.Add($uV) }
                                    else { [void]$script:HeadlessMicLockedUids.Remove($uV) }
                                }
                            }
                            if ($victims.Count -gt 0 -and $cntM -eq 0) {
                                $execFailed = $true
                                $replyLines = if ($act -eq "miclock") { @("Thực hiện khóa mic chưa thành công (0/$($victims.Count) người).") } else { @("Thực hiện mở mic chưa thành công (0/$($victims.Count) người).") }
                            } else {
                                $viaTag = if ($lastMicOut -like "OK_YOUME_KICK*") { " (YouMe kick ${kSecM}s)" } elseif ($lastMicOut -like "OK_YOUME_*") { " (YouMe)" } elseif ($lastMicOut -like "OK_CHATPUSH_*") { " (ChatPush)" } elseif ($lastMicOut -like "OK_GUARD_*") { " (Anti-Mic heal)" } else { "" }
                                $oneLbl = ""
                                if ($victims.Count -eq 1) {
                                    $uOne = [string]$victims[0]
                                    $nOne = if ($script:HeadlessRoomPlayers.ContainsKey($uOne) -and $script:HeadlessRoomPlayers[$uOne] -notmatch '^UID_\d+$') { [string]$script:HeadlessRoomPlayers[$uOne] } elseif ($RecentPlayers.ContainsKey($uOne) -and $RecentPlayers[$uOne] -notmatch '^UID_\d+$') { [string]$RecentPlayers[$uOne] } else { "" }
                                    $oneLbl = if ($nOne) { "$nOne ($uOne)" } else { "UID $uOne" }
                                }
                                $replyLines = if ($act -eq "miclock") {
                                    if ($oneLbl) { @("Đã khóa mic $oneLbl thành công$viaTag.") } else { @("Đã bật khóa mic thành công ($cntM người$viaTag).") }
                                } else {
                                    if ($oneLbl) { @("Đã mở mic $oneLbl thành công$viaTag.") } else { @("Đã tắt khóa mic thành công ($cntM người$viaTag).") }
                                }
                            }
                            Write-BridgeLog "[MICLOCK] $act -> $cntM/$($victims.Count) nguoi ($scopeTxt) last=$lastMicOut"
                        }
                    } elseif ($act -in @("mute_mic","unmute_mic")) {
                        $modeMap = @{ mute_mic = "mute_mic"; unmute_mic = "open_mic" }
                        $mName = $modeMap[$act]
                        $kSecU = if ($plan.arg -match '^\d{2,4}$') { [int]$plan.arg } else { 3600 }
                        $tUid = Resolve-TargetUid $plan.target $roster $RecentPlayers
                        if ($tUid -and (-not (Test-IsOwnerUin $tUid))) {
                            $pcOut2 = ""
                            if ((-not $script:HeadlessAiActive) -and $script:IsHost) { $pcOut2 = Invoke-MwSendMode $mName $tUid }
                            $ymOut2 = Invoke-HeadlessVoiceCtrl $mName $tUid $kSecU
                            $execOut = if ($ymOut2 -like "OK_*") { $ymOut2 } elseif ($pcOut2 -like "OK_*") { $pcOut2 } else { $ymOut2 }
                            Write-BridgeLog "[MW_SEND] $mName $tUid -> ym=$ymOut2 pc=$pcOut2"
                            if ($execOut -match '^ERR') {
                                $execFailed = $true
                                $replyLines = @("Thực hiện khóa/mở mic chưa thành công ($execOut).")
                            } else {
                                if ($act -eq "mute_mic") { [void]$script:HeadlessMicLockedUids.Add($tUid) } else { [void]$script:HeadlessMicLockedUids.Remove($tUid) }
                                if (-not $replyLines -or $replyLines.Count -eq 0) {
                                    $replyLines = if ($act -eq "mute_mic") { @("Đã khóa mic UID $tUid thành công.") } else { @("Đã mở mic UID $tUid thành công.") }
                                }
                            }
                        } else {
                            $execFailed = $true
                            $replyLines = @("Không tìm thấy mục tiêu hợp lệ để thực hiện $act.")
                        }
                    } elseif (-not $script:IsHost) {
                        $execFailed = $true
                        Write-BridgeLog "[ROLE] chan $act (che do khach thu cong)"
                        $replyLines = @("Dang o che do khach (da tat lenh quan tri). Go 'toi la chu phong' de bat lai.")
                    } elseif ($act -eq "music_play") {
                        $mVol = if ($plan.arg2 -match '^\d{1,3}$') { [int]$plan.arg2 } else { 45 }
                        $mRep = $true
                        $songQ = [string]$plan.arg
                        if ($songQ -match '\b(noloop|once)\b') { $mRep = $false; $songQ = ($songQ -replace '\b(noloop|once)\b', '').Trim() }
                        $mMsg = Start-AiRoomMusic $songQ $mVol $mRep
                        $replyLines = @(if ($mMsg) { $mMsg })
                    } elseif ($act -eq "music_stop") {
                        $mKilled = Stop-AllAiMusic
                        Write-BridgeLog "[MUSIC] stop killed=$mKilled"
                        if (Test-IsOwnerUin $uin) {
                            $replyLines = @(if ($mKilled -gt 0) { "Em tắt nhạc cho $(Get-OwnerDisplayName) rồi nha~" } else { "Hiện không có nhạc nào đang phát đâu $(Get-OwnerDisplayName) ạ~" })
                        } else {
                            $replyLines = @(if ($mKilled -gt 0) { "Đã tắt nhạc thành công." } else { "Hiện không có nhạc đang phát." })
                        }
                    } elseif ($act -eq "music_pause") {
                        $okP = [MwMusicPlayer]::SendPipeCmd("PAUSE")
                        Write-BridgeLog "[MUSIC] pause -> $okP"
                        $replyLines = @(if ($okP) { "Đã tạm dừng nhạc thành công." } else { "Hiện không có nhạc đang phát." })
                    } elseif ($act -eq "music_resume") {
                        $okR = [MwMusicPlayer]::SendPipeCmd("RESUME")
                        Write-BridgeLog "[MUSIC] resume -> $okR"
                        $replyLines = @(if ($okR) { "Đã bật tiếp nhạc thành công." } else { "Hiện không có nhạc đang phát." })
                    } elseif ($act -eq "botmic_vol") {
                        $curRv = if ([MwAiVoiceHub]::IsActive()) { [MwAiVoiceHub]::GetVol() } elseif ([MwAiVoiceRunner]::IsRelayActive()) { [MwAiVoiceRunner]::GetRelayVol() } else { [int]$script:AiBotmicVol }
                        $rawV = ([string]$plan.arg).Trim()
                        $newRv = if ($rawV -match '^\+(\d{1,3})$') { $curRv + [int]$Matches[1] }
                                 elseif ($rawV -match '^-(\d{1,3})$') { $curRv - [int]$Matches[1] }
                                 elseif ($rawV -match '(\d{1,3})') { [int]$Matches[1] }
                                 else { 85 }
                        $newRv = [Math]::Max(0, [Math]::Min(200, $newRv))
                        $script:AiBotmicVol = $newRv
                        Save-AiRoles
                        $okRv1 = [MwAiVoiceRunner]::SetRelayVol($newRv)
                        $okRv2 = [MwAiVoiceHub]::SetVolAll($newRv)
                        $okRv = ($okRv1 -or $okRv2)
                        Write-BridgeLog "[AI-BOTMIC] vol $newRv -> live=$okRv"
                        if ($okRv) {
                            $replyLines = @("Em chỉnh âm lượng loa phòng thành ${newRv}% cho $(Get-OwnerDisplayName) rồi nha~ (0–200%).")
                        } else {
                            $replyLines = @("Em đã đặt sẵn mức loa phòng là ${newRv}% cho $(Get-OwnerDisplayName) rồi ạ~ (sẽ áp dụng ngay khi bật /AI botmic).")
                        }
                    } elseif ($act -eq "music_vol") {
                        $rawNum = if ($plan.arg -match '(\d{1,3})') { [int]$Matches[1] } else { 45 }
                        if ((-not (Test-AnyMusicPlaying)) -and ([MwAiVoiceRunner]::IsRelayActive() -or [MwAiVoiceHub]::IsActive())) {
                            $newRv = [Math]::Max(0, [Math]::Min(200, $rawNum))
                            $script:AiBotmicVol = $newRv
                            Save-AiRoles
                            $okRv1 = [MwAiVoiceRunner]::SetRelayVol($newRv)
                            $okRv2 = [MwAiVoiceHub]::SetVolAll($newRv)
                            $okRv = ($okRv1 -or $okRv2)
                            Write-BridgeLog "[AI-BOTMIC] vol(via music_vol) $newRv -> live=$okRv"
                            $replyLines = @("Em chỉnh âm lượng loa phòng thành ${newRv}% cho $(Get-OwnerDisplayName) rồi nha~ (0–200%).")
                        } else {
                            $vNum = [Math]::Max(0, [Math]::Min(100, $rawNum))
                            $okV = [MwMusicPlayer]::SendPipeCmd("VOL $vNum")
                            Write-BridgeLog "[MUSIC] vol $vNum -> $okV"
                            $replyLines = @(if ($okV) { "Đã chỉnh âm lượng nhạc thành công: $vNum%." } else { "Hiện không có nhạc hay loa phòng đang phát (gõ /AI vol loa <0-200> để đặt sẵn mức loa)." })
                        }
                    } elseif ($act -eq "music_eq") {
                        $eqP = if ($plan.arg) { ([string]$plan.arg).ToLower().Trim() } else { "hifi" }
                        $okE = [MwMusicPlayer]::SetEq($eqP)
                        $eqDesc = @{ hifi = "Hi-Fi"; bass = "Bass mạnh"; vocal = "Rõ lời"; chill = "Êm dịu"; raw = "Âm gốc" }
                        $lbl = if ($eqDesc.ContainsKey($eqP)) { $eqDesc[$eqP] } else { $eqP }
                        Write-BridgeLog "[MUSIC] eq $eqP -> $okE"
                        $replyLines = @("Đã bật chế độ nhạc $lbl thành công.")
                    } elseif ($act -eq "music_status") {
                        $replyLines = @([MwMusicPlayer]::StatusLine())
                    } elseif ($act -eq "music_list") {
                        $replyLines = Get-LocalMusicListLines
                    } elseif ($act -eq "rainbow") {
                        $txt = if ($plan.arg) { $plan.arg } else { $plan.reply }
                        $cols = @("#R","#O","#Y","#G","#B","#P")
                        $words = $txt -split '\s+'
                        $rb = for ($wi = 0; $wi -lt $words.Length; $wi++) { $cols[$wi % $cols.Length] + $words[$wi] }
                        $null = Send-RawRoomChat ($rb -join ' ')
                        $replyLines = @()
                    } elseif ($act -eq "autokill_add") {
                        if ($script:HeadlessAiActive) {
                            $execFailed = $true
                            $replyLines = @("Chế độ điện thoại/Headless không chạy autokill Lua (dùng /AI autokick <tên/UID> hoặc chơi trên MiniGameApp PC).")
                        } else {
                            $tUid = Resolve-TargetUid $plan.target $roster $RecentPlayers
                            if ($tUid -match '^\d{5,}$' -and (-not (Test-IsOwnerUin $tUid))) {
                                $null = $AutoKillSet.Add($tUid)
                                $null = Invoke-RoomAction "kill" $uin $tUid "" ""
                                Write-BridgeLog "[AUTOKILL] added $tUid"
                            } else {
                                $execFailed = $true
                                $replyLines = @("Khong tim thay muc tieu hop le de bat autokill.")
                            }
                        }
                    } elseif ($act -eq "autokill_del") {
                        if ($plan.target -eq "all") { $AutoKillSet.Clear() }
                        else {
                            $tUid = Resolve-TargetUid $plan.target $roster $RecentPlayers
                            if ($tUid) { $null = $AutoKillSet.Remove($tUid) }
                        }
                        Write-BridgeLog "[AUTOKILL] removed $($plan.target)"
                    } elseif ($act -eq "fake_chat") {
                        $tUid = Resolve-TargetUid $plan.target $roster $RecentPlayers
                        $fName = if ($tUid -and $RecentPlayers.ContainsKey($tUid)) { [string]$RecentPlayers[$tUid] } elseif ($plan.arg2) { $plan.arg2 } else { $plan.target }
                        $fText = if ($plan.arg) { $plan.arg } else { $plan.reply }
                        $colon = [Text.Encoding]::UTF8.GetString([byte[]]@(0xEF,0xBC,0x9A))
                        $fakeLine = "#L" + $fName + "#n" + $colon + "#n#cffffff" + $fText
                        $fSent = Send-RawRoomChat $fakeLine
                        Write-BridgeLog "[FAKE_CHAT] ($($fSent.result)) $fName : $fText"
                        $replyLines = @()
                    } elseif ($act -eq "autokick_add") {
                        $tUid = Resolve-TargetUid $plan.target $roster $RecentPlayers
                        if ($tUid -match '^\d{5,}$' -and (-not (Test-IsOwnerUin $tUid))) {
                            $null = $AutoKickSet.Add($tUid)
                            if (-not $script:HeadlessAiActive) { $null = Invoke-RoomAction "kick" $uin $tUid "ban" "" }
                            $null = Invoke-MwSendMode "kick" $tUid
                            Write-BridgeLog "[AUTOKICK] added $tUid"
                        } else {
                            $execFailed = $true
                            $replyLines = @("Khong xac dinh duoc UID hop le de bat autokick.")
                        }
                    } elseif ($act -eq "autokick_del") {
                        if ($plan.target -eq "all") {
                            $AutoKickSet.Clear()
                            Write-BridgeLog "[AUTOKICK] cleared all"
                        } else {
                            $tUid = Resolve-TargetUid $plan.target $roster $RecentPlayers
                            if ($tUid) { $null = $AutoKickSet.Remove($tUid) }
                            Write-BridgeLog "[AUTOKICK] removed $($plan.target)"
                        }
                    } elseif ($act -eq "stop_cloud") {
                        Stop-Process -Name mw_cloud_keeper -Force -ErrorAction SilentlyContinue
                        Write-BridgeLog "[CLOUD] stop mw_cloud_keeper"
                        $replyLines = @("Da tat tien trinh giu phong cloud (mw_cloud_keeper).")
                    } elseif ($act -eq "start_cloud") {
                        $keeperDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
                        $keeperExe = Join-Path $keeperDir "mw_cloud_keeper.exe"
                        if (Test-Path $keeperExe) {
                            Start-Process -FilePath $keeperExe -WorkingDirectory $keeperDir -WindowStyle Hidden -ErrorAction SilentlyContinue
                            Write-BridgeLog "[CLOUD] start mw_cloud_keeper"
                            $replyLines = @("Da bat tien trinh giu phong cloud (mw_cloud_keeper).")
                        } else {
                            $execFailed = $true
                            $replyLines = @("Không tìm thấy mw_cloud_keeper.exe.")
                        }
                    } elseif ($act -eq "leave_room") {
                        if ($script:HeadlessAiActive) {
                            $execFailed = $true
                            $replyLines = @("Chế độ điện thoại/Headless không điều khiển thoát phòng trên client (hãy tự thoát trên máy).")
                        } else {
                            $null = Invoke-IpcCmd @{ cmd = "leave_room" }
                            Write-BridgeLog "[ROOM] leave_room"
                        }
                    } elseif ($act -eq "kick") {
                        $tNorm = if ($plan.target -in @("all","others")) { $plan.target } else { Resolve-TargetUid $plan.target $roster $RecentPlayers }
                        if (-not $tNorm -or (Test-IsOwnerUin $tNorm)) {
                            $execFailed = $true
                            $replyLines = @("Khong tim thay muc tieu hop le de kick.")
                        } elseif ($script:HeadlessAiActive -and ($tNorm -in @("all","others"))) {
                            $execFailed = $true
                            $replyLines = @("Chế độ điện thoại/Headless chỉ kick từng người qua UID/tên (VD: /AI kick <tên/UID>).")
                        } else {
                            $execRes = if ($script:HeadlessAiActive) { $null } else { Invoke-RoomAction "kick" $uin $tNorm $plan.arg $plan.arg2 }
                            $luaStr = if ($execRes -and $execRes.result) { [string]$execRes.result } else { $(if ($script:HeadlessAiActive) { "skip_headless" } else { "ERR_IPC" }) }
                            $mwRes = if ($tNorm -match '^\d{5,}$') { Invoke-MwKickCombo $tNorm } else { "skip" }
                            Write-BridgeLog "[EXEC] action=kick target=$tNorm arg=$($plan.arg) -> lua=$luaStr mw=$mwRes"
                            if (($luaStr -eq "OK_KICK:0" -or $luaStr -match '^ERR' -or $luaStr -eq "skip_headless") -and ($mwRes -eq "skip" -or $mwRes -match '^ERR')) {
                                $execFailed = $true
                                $replyLines = @("Không đá được mục tiêu lúc này ($mwRes).")
                            }
                        }
                    } elseif ($act -in @("mute_chat","unmute_chat")) {
                        if ($script:HeadlessAiActive) {
                            $execFailed = $true
                            $replyLines = @("Chế độ điện thoại/Headless không chạy khóa/mở chat Lua (chỉ có trên MiniGameApp PC).")
                        } elseif ($act -eq "unmute_chat" -and ($plan.target -in @("all","others","tat ca","het"))) {
                            $allMuted = Get-MutedChatUids
                            if ($allMuted.Count -gt 0) {
                                $uCnt = 0
                                foreach ($mu in $allMuted) {
                                    $fbN = if ($RecentPlayers.ContainsKey($mu)) { [string]$RecentPlayers[$mu] } else { "" }
                                    $eo = Invoke-PureMuteChat $mu $false $fbN
                                    if ($GuardStrikes.ContainsKey($mu)) { $GuardStrikes.Remove($mu) }
                                    $null = $GuardMuted.Remove($mu)
                                    if ($eo -like "OK_*") { $uCnt++ }
                                }
                                Write-BridgeLog "[PURE_CHAT] unmute_chat ALL -> $uCnt/$($allMuted.Count)"
                                $replyLines = @("Đã mở khóa mõm toàn bộ ($uCnt người).")
                            } else {
                                $execFailed = $true
                                $replyLines = @("Không có ai đang bị khóa mõm.")
                            }
                        } else {
                            $tUid = Resolve-TargetUid $plan.target $roster $RecentPlayers
                            if (-not $tUid -and $act -eq "unmute_chat") {
                                if ($script:LastMutedUid) { $tUid = $script:LastMutedUid }
                                else {
                                    $mList = Get-MutedChatUids
                                    if ($mList.Count -gt 0) { $tUid = $mList[$mList.Count - 1] }
                                }
                            }
                            if ($tUid -and (-not (Test-IsOwnerUin $tUid))) {
                                $fbNick = if ($RecentPlayers.ContainsKey($tUid)) { [string]$RecentPlayers[$tUid] } else { "" }
                                $execOut = Invoke-PureMuteChat $tUid ($act -eq "mute_chat") $fbNick
                                if ($act -eq "unmute_chat") {
                                    if ($GuardStrikes.ContainsKey($tUid)) { $GuardStrikes.Remove($tUid) }
                                    $null = $GuardMuted.Remove($tUid)
                                }
                                Write-BridgeLog "[PURE_CHAT] $act $tUid -> $execOut"
                                if ($execOut -match '^ERR') {
                                    $execFailed = $true
                                    $replyLines = @("Thực hiện chưa thành công.")
                                }
                            } else {
                                $execFailed = $true
                                $replyLines = @("Không tìm thấy mục tiêu hợp lệ để thực hiện $act.")
                            }
                        }
                    } else {
                        $resolvedTgt = if ($plan.target -and $plan.target -notin @("0","all","others") -and $plan.target -notmatch '^\d{5,}$') {
                            $rUid = Resolve-TargetUid $plan.target $roster $RecentPlayers
                            if ($rUid) { $rUid } else { $plan.target }
                        } else { $plan.target }
                        $effArg2 = [string]$plan.arg2
                        if ($act -in @("spawn_mob","spawn_item") -and (-not ($effArg2 -match '^\d+$') -or [int]$effArg2 -le 1)) {
                            if ($qNorm -match '\b(\d{1,3})\s*x?\s*(?:con|cai|vien|quai|ga|vit|cuu|bo|lon|heo|soi|cao|meo|gau|cho|rong|khung\s*long|da\s*nhan|monster|zombie)\b') {
                                $effArg2 = $Matches[1]
                            } elseif ($qNorm -match '\b(?:quai|ga|vit|cuu|bo|lon|heo|soi|cao|meo|gau|cho|rong|khung\s*long|da\s*nhan|monster|zombie)\s+x?\s*(\d{1,3})\b') {
                                $effArg2 = $Matches[1]
                            } elseif ($qNorm -match '\b(\d{1,3})\s*x\b') {
                                $effArg2 = $Matches[1]
                            }
                        }
                        if ($script:HeadlessAiActive) {
                            $execFailed = $true
                            Write-BridgeLog "[HEADLESS-AI] Blocked Lua-only host action=$act (no local MiniGameApp host)"
                            $replyLines = @("Chế độ điện thoại/Headless không chạy được lệnh sửa map/nhân vật ($act); chỉ dùng được AI chat, tra cứu, botmic, nối chat, nhạc.")
                        } else {
                            $execRes = Invoke-RoomAction $act $uin $resolvedTgt $plan.arg $effArg2
                            $resStr = if ($execRes -and $execRes.result) { [string]$execRes.result } else { "ERR_IPC" }
                            Write-BridgeLog "[EXEC] action=$act target=$resolvedTgt arg=$($plan.arg) arg2=$effArg2 -> $resStr"
                            if ($resStr -match '^ERR' -or $resStr -match ':0$') {
                                $execFailed = $true
                                $errMsg = switch -Regex ($resStr) {
                                    'ERR_NO_POS'    { "Chưa lấy được vị trí nhân vật trong phòng." }
                                    'ERR_NO_TARGET' { "Không tìm thấy mục tiêu hợp lệ." }
                                    ':0$'           { "Không có mục tiêu nào bị tác động." }
                                    default         { "Thực hiện chưa thành công." }
                                }
                                $replyLines = @($errMsg)
                            }
                        }
                    }
                } elseif ($act -eq "players") {
                    if ($roster) {
                        $pfx = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("UGjDsm5nIGhp4buHbiBjw7M6IA=="))
                        $replyLines = @($pfx + ($roster -replace '\|', ', '))
                    }
                } elseif ($act -eq "help") {
                    $replyLines = Get-RoleGuideLines "auto" $uin
                }
                # Thuc thi cac buoc lien hoan (actions) khi chu nhan goi chuoi lenh (tu dong bo qua neu actions[0] trung lenh chinh)
                if (((Test-IsOwnerUin $uin) -or (Get-UserRoleLevel $uin) -ge 2) -and $script:IsHost -and $plan.actions -and $plan.actions.Count -gt 0) {
                    $chainExecuted = 0
                    $chainSkippedHeadless = New-Object System.Collections.Generic.List[string]
                    $chainFailed = New-Object System.Collections.Generic.List[string]
                    for ($si = 0; $si -lt $plan.actions.Count; $si++) {
                        $step = $plan.actions[$si]
                        $sAct = [string]$step.action
                        if (-not $sAct -or $sAct -eq "chat" -or $sAct -eq "help" -or $sAct -eq "players") { continue }
                        if ($si -eq 0 -and $sAct -eq $act -and [string]$step.target -eq [string]$plan.target -and [string]$step.arg -eq [string]$plan.arg) { continue }
                        if (($AdminActions -contains $sAct) -and (Test-CanUseAction $uin $sAct)) {
                            $sTgt = if ($step.target -and $step.target -notin @("0","all","others") -and $step.target -notmatch '^\d{5,}$') {
                                $ru = Resolve-TargetUid $step.target $roster $RecentPlayers
                                if ($ru) { $ru } else { $step.target }
                            } else { $step.target }
                            if ($script:HeadlessAiActive -and ($sAct -in @("mute_chat","unmute_chat","autokill_add","leave_room","anti_map_on","anti_map_off"))) {
                                $chainSkippedHeadless.Add($sAct)
                                Write-BridgeLog "[CHAIN #$si] skipped PC-only $sAct in headless mode"
                            } elseif ($sAct -in @("mute_chat","unmute_chat")) {
                                if ($sTgt -match '^\d{5,}$' -and (-not (Test-IsOwnerUin $sTgt))) {
                                    $fbN = if ($RecentPlayers.ContainsKey($sTgt)) { [string]$RecentPlayers[$sTgt] } else { "" }
                                    $mo = Invoke-PureMuteChat $sTgt ($sAct -eq "mute_chat") $fbN
                                    if ($sAct -eq "unmute_chat") {
                                        if ($GuardStrikes.ContainsKey($sTgt)) { $GuardStrikes.Remove($sTgt) }
                                        $null = $GuardMuted.Remove($sTgt)
                                    }
                                    if ($mo -and $mo -notmatch '^ERR') { $chainExecuted++ } else { $chainFailed.Add("$sAct($sTgt)") }
                                    Write-BridgeLog "[CHAIN #$si] $sAct $sTgt -> $mo"
                                } else {
                                    $chainFailed.Add("$sAct($sTgt)")
                                }
                            } elseif ($sAct -in @("mute_mic","unmute_mic")) {
                                $mm = @{ mute_mic = "mute_mic"; unmute_mic = "open_mic" }[$sAct]
                                if ($sTgt -match '^\d{5,}$' -and (-not (Test-IsOwnerUin $sTgt))) {
                                    $pMo = if ((-not $script:HeadlessAiActive) -and $script:IsHost) { Invoke-MwSendMode $mm $sTgt } else { "" }
                                    $yMo = Invoke-HeadlessVoiceCtrl $mm $sTgt 3600
                                    $mo = if ($yMo -like "OK_*") { $yMo } elseif ($pMo -like "OK_*") { $pMo } else { $yMo }
                                    if ($mo -like "OK_*") {
                                        $chainExecuted++
                                        if ($sAct -eq "mute_mic") { [void]$script:HeadlessMicLockedUids.Add((Normalize-MwUid $sTgt)) } else { [void]$script:HeadlessMicLockedUids.Remove((Normalize-MwUid $sTgt)) }
                                    } else { $chainFailed.Add("$sAct($sTgt)") }
                                    Write-BridgeLog "[CHAIN #$si] $mm $sTgt -> $mo"
                                } else {
                                    $chainFailed.Add("$sAct($sTgt)")
                                }
                            } elseif ($sAct -in @("miclock","micunlock")) {
                                $mm2 = if ($sAct -eq "miclock") { "mute_mic" } else { "open_mic" }
                                if (-not $script:MicTargets) { $script:MicTargets = @{} }
                                if ($sTgt -match '^\d{5,}$' -and (-not (Test-IsOwnerUin $sTgt))) {
                                    $uN2 = Normalize-MwUid $sTgt
                                    if ($uN2 -and (-not (Test-IsOwnerUin $uN2))) {
                                        if ($sAct -eq "miclock") { $script:MicTargets[$uN2] = $true }
                                        elseif ($script:MicTargets.ContainsKey($uN2)) { $script:MicTargets.Remove($uN2) }
                                        $pMo2 = if ((-not $script:HeadlessAiActive) -and $script:IsHost) { Invoke-MwSendMode $mm2 $uN2 } else { "" }
                                        $yMo2 = Invoke-HeadlessVoiceCtrl $mm2 $uN2 3600
                                        $mo = if ($yMo2 -like "OK_*") { $yMo2 } elseif ($pMo2 -like "OK_*") { $pMo2 } else { $yMo2 }
                                        if ($mo -like "OK_*") {
                                            $chainExecuted++
                                            if ($sAct -eq "miclock") { [void]$script:HeadlessMicLockedUids.Add($uN2) } else { [void]$script:HeadlessMicLockedUids.Remove($uN2) }
                                        } else { $chainFailed.Add("$sAct($uN2)") }
                                        Write-BridgeLog "[CHAIN #$si] $sAct $uN2 -> $mo"
                                    }
                                } elseif ($sTgt -in @("all","others","0","")) {
                                    if ($sAct -eq "miclock") {
                                        $script:MicLockAll = $true
                                        $script:HeadlessMicLockCh = Get-CurrentYouMeChannel
                                    } else {
                                        $script:MicLockAll = $false
                                        $script:MicTargets = @{}
                                        $script:HeadlessMicLockedUids.Clear()
                                    }
                                    $allC = New-Object System.Collections.Generic.List[string]
                                    foreach ($ce in ($roster -split '\|')) {
                                        $cep = $ce -split '=', 2
                                        if ($cep.Length -eq 2) {
                                            $cu = Normalize-MwUid $cep[0]
                                            if ($cu -and (-not (Test-IsOwnerUin $cu))) {
                                                $allC.Add($cu)
                                                if ((-not $script:HeadlessAiActive) -and $script:IsHost) { $null = Invoke-MwSendMode $mm2 $cu }
                                            }
                                        }
                                    }
                                    if ($allC.Count -gt 0) {
                                        $bC = Invoke-HeadlessVoiceCtrlBatch $mm2 ($allC.ToArray()) 3600
                                        foreach ($cu in $allC) {
                                            if ($bC.ContainsKey($cu) -and $bC[$cu] -like "OK_*") {
                                                if ($sAct -eq "miclock") { [void]$script:HeadlessMicLockedUids.Add($cu) } else { [void]$script:HeadlessMicLockedUids.Remove($cu) }
                                            }
                                        }
                                    }
                                    $chainExecuted++
                                    Write-BridgeLog "[CHAIN #$si] $sAct all ($($allC.Count))"
                                }
                            } elseif ($sAct -eq "xoanguoi") {
                                $xResC = Invoke-No1001SwarmAttack "xoanguoi" ([string]$sTgt) ([string]$step.arg) ([string]$step.arg2) $roster $RecentPlayers
                                if ($xResC -notmatch 'thất bại|Thiếu|Chưa xác định|không hỗ trợ') { $chainExecuted++ } else { $chainFailed.Add("xoanguoi($sTgt)") }
                                Write-BridgeLog "[CHAIN #$si] xoanguoi -> $xResC"
                            } elseif ($sAct -in @("botlag","crashmap")) {
                                $lResC = Invoke-No1001SwarmAttack "botlag" ([string]$sTgt) ([string]$step.arg) ([string]$step.arg2) $roster $RecentPlayers
                                if ($lResC -notmatch 'thất bại|Thiếu|Chưa xác định|không hỗ trợ') { $chainExecuted++ } else { $chainFailed.Add("$sAct($sTgt)") }
                                Write-BridgeLog "[CHAIN #$si] $sAct -> $lResC"
                            } elseif ($sAct -eq "stoplag") {
                                $scC = Stop-No1001SwarmAttack "both"
                                $chainExecuted++
                                Write-BridgeLog "[CHAIN #$si] stoplag ($scC)"
                            } elseif ($sAct -eq "rainbow") {
                                $txtC = if ($step.arg) { [string]$step.arg } else { "" }
                                if ($txtC) {
                                    $colsC = @("#R","#O","#Y","#G","#B","#P")
                                    $wordsC = $txtC -split '\s+'
                                    $rbC = for ($wiC = 0; $wiC -lt $wordsC.Length; $wiC++) { $colsC[$wiC % $colsC.Length] + $wordsC[$wiC] }
                                    $null = Send-RawRoomChat ($rbC -join ' ')
                                    $chainExecuted++
                                }
                                Write-BridgeLog "[CHAIN #$si] rainbow"
                            } elseif ($sAct -eq "music_eq") {
                                $eqC = if ($step.arg) { ([string]$step.arg).ToLower().Trim() } else { "hifi" }
                                $null = [MwMusicPlayer]::SetEq($eqC)
                                $chainExecuted++
                                Write-BridgeLog "[CHAIN #$si] music_eq $eqC"
                            } elseif ($sAct -eq "stop_cloud") {
                                Stop-Process -Name mw_cloud_keeper -Force -ErrorAction SilentlyContinue
                                $chainExecuted++
                                Write-BridgeLog "[CHAIN #$si] stop_cloud"
                            } elseif ($sAct -eq "start_cloud") {
                                $keeperExeC = Join-Path $script:BridgeDir "mw_cloud_keeper.exe"
                                if (Test-Path $keeperExeC) {
                                    Start-Process -FilePath $keeperExeC -WorkingDirectory $script:BridgeDir -WindowStyle Hidden -ErrorAction SilentlyContinue
                                    $chainExecuted++
                                } else {
                                    $chainFailed.Add("start_cloud")
                                }
                                Write-BridgeLog "[CHAIN #$si] start_cloud"
                            } elseif ($sAct -eq "kick") {
                                if ($script:HeadlessAiActive) {
                                    if ($sTgt -match '^\d{5,}$' -and (-not (Test-IsOwnerUin $sTgt))) {
                                        $mwK = Invoke-MwKickCombo $sTgt
                                        if ($mwK -like "OK_*") { $chainExecuted++ } else { $chainFailed.Add("kick($sTgt)") }
                                        Write-BridgeLog "[CHAIN #$si] kick $sTgt -> headless_cp=$mwK"
                                    } else {
                                        $chainFailed.Add("kick($sTgt)")
                                        Write-BridgeLog "[CHAIN #$si] kick '$sTgt' -> ERR_NO_TARGET (headless requires valid room player or UID)"
                                    }
                                } elseif ($sTgt -and (-not (Test-IsOwnerUin $sTgt))) {
                                    $kr = Invoke-RoomAction "kick" $uin $sTgt $step.arg $step.arg2
                                    $mwK = if ($sTgt -match '^\d{5,}$') { Invoke-MwKickCombo $sTgt } else { "skip" }
                                    $krStr = if ($kr -and $kr.result) { [string]$kr.result } else { "ERR_IPC" }
                                    if (($krStr -eq "OK_KICK:0" -or $krStr -match '^ERR') -and ($mwK -eq "skip" -or $mwK -match '^ERR')) {
                                        $chainFailed.Add("kick($sTgt)")
                                    } else {
                                        $chainExecuted++
                                    }
                                    Write-BridgeLog "[CHAIN #$si] kick $sTgt -> lua=$krStr mw=$mwK"
                                } else {
                                    $chainFailed.Add("kick($sTgt)")
                                }
                            } elseif ($sAct -eq "autokick_add") {
                                if ($sTgt -match '^\d{5,}$' -and (-not (Test-IsOwnerUin $sTgt))) {
                                    $null = $AutoKickSet.Add($sTgt)
                                    if (-not $script:HeadlessAiActive) { $null = Invoke-RoomAction "kick" $uin $sTgt "ban" "" }
                                    $null = Invoke-MwSendMode "kick" $sTgt
                                    $chainExecuted++
                                    Write-BridgeLog "[CHAIN #$si] autokick_add $sTgt"
                                } else {
                                    $chainFailed.Add("autokick_add($sTgt)")
                                }
                            } elseif ($sAct -eq "autokick_del") {
                                if ($sTgt -eq "all") { $AutoKickSet.Clear() } elseif ($sTgt) { $null = $AutoKickSet.Remove($sTgt) }
                                $chainExecuted++
                                Write-BridgeLog "[CHAIN #$si] autokick_del $sTgt"
                            } elseif ($sAct -eq "autokill_add") {
                                if ((-not $script:HeadlessAiActive) -and $sTgt -match '^\d{5,}$' -and (-not (Test-IsOwnerUin $sTgt))) {
                                    $null = $AutoKillSet.Add($sTgt)
                                    $null = Invoke-RoomAction "kill" $uin $sTgt "" ""
                                    $chainExecuted++
                                    Write-BridgeLog "[CHAIN #$si] autokill_add $sTgt"
                                }
                            } elseif ($sAct -eq "autokill_del") {
                                if ($sTgt -eq "all") { $AutoKillSet.Clear() } elseif ($sTgt) { $null = $AutoKillSet.Remove($sTgt) }
                                $chainExecuted++
                                Write-BridgeLog "[CHAIN #$si] autokill_del $sTgt"
                            } elseif ($sAct -eq "guard_on") {
                                $GuardEnabled = $true; $GuardMode = "mute"
                                $chainExecuted++
                                Write-BridgeLog "[CHAIN #$si] guard_on"
                            } elseif ($sAct -eq "guard_off") {
                                $GuardEnabled = $false
                                $chainExecuted++
                                Write-BridgeLog "[CHAIN #$si] guard_off"
                            } elseif ($sAct -eq "music_stop") {
                                $mKilledC = Stop-AllAiMusic
                                $chainExecuted++
                                Write-BridgeLog "[CHAIN #$si] music_stop killed=$mKilledC"
                            } elseif ($sAct -eq "music_pause") {
                                $null = [MwMusicPlayer]::SendPipeCmd("PAUSE")
                                $chainExecuted++
                                Write-BridgeLog "[CHAIN #$si] music_pause"
                            } elseif ($sAct -eq "music_resume") {
                                $null = [MwMusicPlayer]::SendPipeCmd("RESUME")
                                $chainExecuted++
                                Write-BridgeLog "[CHAIN #$si] music_resume"
                            } elseif ($sAct -eq "music_vol") {
                                if ($step.arg -match '(\d{1,3})') {
                                    $vC = [Math]::Max(0, [Math]::Min(100, [int]$Matches[1]))
                                    $null = [MwMusicPlayer]::SendPipeCmd("VOL $vC")
                                    $chainExecuted++
                                }
                                Write-BridgeLog "[CHAIN #$si] music_vol $($step.arg)"
                            } elseif ($sAct -eq "music_play") {
                                $mVolC = if ($step.arg2 -match '^\d{1,3}$') { [int]$step.arg2 } else { 45 }
                                $null = Start-AiRoomMusic ([string]$step.arg) $mVolC $true
                                $chainExecuted++
                                Write-BridgeLog "[CHAIN #$si] music_play $($step.arg)"
                            } elseif ($sAct -eq "leave_room") {
                                if (-not $script:HeadlessAiActive) { $null = Invoke-IpcCmd @{ cmd = "leave_room" }; $chainExecuted++ }
                                Write-BridgeLog "[CHAIN #$si] leave_room"
                            } elseif ($sAct -eq "say") {
                                if ($step.arg) { $null = Send-YellowRoomChat ([string]$step.arg); $chainExecuted++ }
                                Write-BridgeLog "[CHAIN #$si] say"
                            } elseif ($sAct -eq "fake_chat") {
                                $fNameC = if ($sTgt -and $RecentPlayers.ContainsKey($sTgt)) { [string]$RecentPlayers[$sTgt] } elseif ($step.arg2) { $step.arg2 } else { $sTgt }
                                $colonC = [Text.Encoding]::UTF8.GetString([byte[]]@(0xEF,0xBC,0x9A))
                                $null = Send-RawRoomChat ("#L" + $fNameC + "#n" + $colonC + "#n#cffffff" + [string]$step.arg)
                                $chainExecuted++
                                Write-BridgeLog "[CHAIN #$si] fake_chat $fNameC"
                            } elseif ($script:HeadlessAiActive) {
                                $chainSkippedHeadless.Add($sAct)
                                Write-BridgeLog "[CHAIN #$si] skipped Lua-only $sAct in headless mode"
                            } else {
                                $sr2 = Invoke-RoomAction $sAct $uin $sTgt $step.arg $step.arg2
                                $sr2Res = if ($sr2 -and $sr2.result) { [string]$sr2.result } else { "ERR_IPC" }
                                if ($sr2Res -match '^ERR' -or $sr2Res -match ':0$') { $chainFailed.Add("$sAct($sTgt)") } else { $chainExecuted++ }
                                Write-BridgeLog "[CHAIN #$si] $sAct target=$sTgt arg=$($step.arg) arg2=$($step.arg2) -> $sr2Res"
                            }
                            Start-Sleep -Milliseconds 90
                        }
                    }
                    if ($act -eq "chat" -and $chainExecuted -eq 0 -and ($chainSkippedHeadless.Count -gt 0 -or $chainFailed.Count -gt 0)) {
                        $execFailed = $true
                        if ($chainSkippedHeadless.Count -gt 0) {
                            $replyLines = @("Chế độ điện thoại/Headless không chạy được lệnh Lua ($($chainSkippedHeadless -join ', ')); chỉ dùng được AI chat, tra cứu, botmic, nối chat, nhạc, kick UID.")
                        } else {
                            $replyLines = @("Không tìm thấy mục tiêu hợp lệ hoặc thực hiện chưa thành công ($($chainFailed -join ', ')).")
                        }
                    }
                }
                # Bo goi LLM thu 2 (Invoke-DynamicActionQuip ton them 1.4-2s moi lenh) de lenh fast-path phan hoi tuc thi (<150ms)
                $dataOnlyActs = @("web_search","check_ig","check_discord","check_tiktok","soi_all","analyze_social","check_uid","botmic_de","botmic_stop","botmic_vol","botchat_de","botchat_stop","chatma","chat_bridge_start","chat_bridge_stop","chat_bridge_status","mic_bridge_start","mic_bridge_stop","mic_bridge_status","mic_chat_bridge_start","mic_listen_only","mic_listen_private","mic_speak_only","connect_full_room","find_connect_busy","role_guide","role_list","role_check","role_set","role_del","role_clear","check_alts","micwho","players","chat_stats","guard_status","anti_map_status","antimic_on","antimic_off","antimic_status","autokick_list","scan_rooms","fake_chat","rainbow","say","help","chat","music_play","music_stop","music_pause","music_resume","music_vol","music_eq","music_status","music_list")
                $replyNorm0 = if ($replyLines.Count -ge 1) { Remove-Diacritics ([string]$replyLines[0]) } else { "" }
                if ($false -and $isFastPlan -and (-not $execFailed) -and (Test-IsOwnerUin $uin) -and ($dataOnlyActs -notcontains $act) -and $replyLines.Count -eq 1 -and $replyNorm0 -notmatch '^(?:Khong|Chua|Thuc hien chua|Lenh khong|Dang o che do)') {
                    if ($null -eq $recentChatText) { $recentChatText = Get-RecentRoomChat }
                    $tgtLbl = if ($plan.target -eq "others" -or $plan.target -eq "all") { "cả phòng" } elseif ($RecentPlayers.ContainsKey([string]$plan.target)) { [string]$RecentPlayers[[string]$plan.target] } else { [string]$plan.target }
                    $dynLine = Invoke-DynamicActionQuip $q $act $tgtLbl "OK" $recentChatText $histText $replyLines[0]
                    if ($dynLine) { $replyLines = @($dynLine) }
                }
                $summaryReply = ($replyLines -join " | ")
                $roleTagH = if (Test-IsOwnerUin $uin) { "CHỦ NHÂN" } else { "KHÁCH" }
                $hEntry = "[$roleTagH $spk/$uin]: $q -> AI($act): $summaryReply"
                $History.Add($hEntry)
                if ($History.Count -gt 12) { $History.RemoveAt(0) }
                if (Test-IsOwnerUin $uin) {
                    $OwnerHistory.Add($hEntry)
                    if ($OwnerHistory.Count -gt 8) { $OwnerHistory.RemoveAt(0) }
                } else {
                    $GuestHistory.Add($hEntry)
                    if ($GuestHistory.Count -gt 8) { $GuestHistory.RemoveAt(0) }
                }
                if (-not $PlayerMemory.ContainsKey($uin)) { $PlayerMemory[$uin] = New-Object System.Collections.Generic.List[string] }
                $PlayerMemory[$uin].Add("Hoi:'$q' -> Dap:'$summaryReply'")
                if ($PlayerMemory[$uin].Count -gt 3) { $PlayerMemory[$uin].RemoveAt(0) }
                foreach ($lineOut in $replyLines) {
                    if ($lineOut) {
                        $sent = Send-YellowRoomChat $lineOut
                        Write-BridgeLog "[AI->ROOM] ($($sent.result)): $lineOut"
                        Start-Sleep -Milliseconds 30
                    }
                }
                $RecentCmds[$dedupKey] = [DateTime]::UtcNow
            }
        }
    }
    } catch {
        try { Write-BridgeLog "[MAIN-ERR] $($_.Exception.Message) @ line $($_.InvocationInfo.ScriptLineNumber)" } catch {}
        Start-Sleep -Milliseconds 300
    }
    $hotMode = $script:AiChatBridgeOn -or $script:HeadlessAiActive -or [MwHeadlessAiFollower]::IsAlive() -or ([MwAiChatHub]::CountAlive() -gt 0) -or [MwAiVoiceHub]::IsActive() -or [MwAiChatWatchRunner]::IsAlive() -or (([DateTime]::UtcNow - $script:LastActivityUtc).TotalSeconds -lt 6.0)
    Start-Sleep -Milliseconds $(if ($hotMode) { 120 } else { 250 })
}
