; ============================================================================
;  Updater.ahk - checks a GitHub release repo for newer versions, shows
;  simplified changelogs, and safely updates files without wiping user data.
; ============================================================================

class Updater {
    ; Public release repository (format: "owner/repo").
    static Repo := "SimpForCereal/SFCHub"
    static ReleasesApi => "https://api.github.com/repos/" this.Repo "/releases/latest"
    static UserAgent => "SFC-ScriptHub-Updater"

    ; Placeholder text shown when previewing or when a release has no changelog body.
    static PlaceholderChangelog := (
        "• Placeholder changelog — release repo not set up yet.`n"
        . "• Add your simplified release notes in the GitHub release description.`n"
        . "• Once published, users will see the newest changes right here."
    )

    static checking := false
    static promptOpen := false

    static IsPlaceholder() {
        return InStr(this.Repo, "YOUR_") || !RegExMatch(this.Repo, "^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")
    }

    static AutoEnabled() {
        return IniRead(IniPath(), "updates", "AutoCheck", "1") != "0"
    }

    static SkippedVersion() {
        return Trim(IniRead(IniPath(), "updates", "SkipVersion", ""))
    }

    ; Uses InstalledVersion from settings.ini when a GitHub release was installed without bumping APP_VERSION
    ; inside App.ahk, so users never get stuck in an infinite update loop. Switches back automatically the
    ; moment a newer App.ahk ships with a changed APP_VERSION.
    static CurrentVersion() {
        instVer := Trim(IniRead(IniPath(), "updates", "InstalledVersion", ""))
        instBase := Trim(IniRead(IniPath(), "updates", "InstalledForAppVer", ""))
        if (instVer != "" && instBase = APP_VERSION && this.CompareVersions(instVer, APP_VERSION) > 0)
            return instVer
        return APP_VERSION
    }

    static ReadAppVersionFromFile(path) {
        try {
            txt := FileRead(path, "UTF-8")
            if RegExMatch(txt, 'global\s+APP_VERSION\s*:=\s*"([^"]+)"', &m)
                return Trim(m[1])
        }
        return ""
    }

    ; ---------- public entry points ----------

    ; manual = false for silent startup check, true when user clicks "Check updates"
    static Check(manual := false) {
        if (this.checking || this.promptOpen)
            return
        if !manual {
            if !this.AutoEnabled()
                return
            if (IsSet(St) && St.HasOwnProp("busy") && St.busy)
                return
        }
        if this.IsPlaceholder() {
            if manual
                this.ShowPlaceholderNotice()
            return
        }
        this.checking := true
        try {
            info := this.FetchLatest()
            if !info.ok {
                if manual
                    this.Notice("Update Check", info.error)
                else if (info.error != "")
                    LogLine("UPDATE: " info.error)
                return
            }
            curVer := this.CurrentVersion()
            cmp := this.CompareVersions(info.version, curVer)
            if (cmp <= 0) {
                if manual
                    this.Notice("Up to Date", "You are already on the latest version (v" curVer ").")
                return
            }
            if (!manual && this.CompareVersions(info.version, this.SkippedVersion()) = 0)
                return
            if (!manual && IsSet(St) && St.HasOwnProp("busy") && St.busy)
                return
            LogLine("UPDATE: New version available (v" curVer " -> v" info.version ").")
            this.ShowPrompt(info)
        } catch Error as e {
            if manual
                this.Notice("Update Check Failed", "Could not check for updates: " e.Message)
            else
                LogLine("UPDATE: check failed (" e.Message ")")
        } finally {
            this.checking := false
        }
    }

    ; ---------- GitHub Releases API ----------

    static FetchLatest() {
        req := ComObject("WinHttp.WinHttpRequest.5.1")
        req.SetTimeouts(3000, 3000, 6000, 6000)
        req.Open("GET", this.ReleasesApi, false)
        req.SetRequestHeader("User-Agent", this.UserAgent)
        req.SetRequestHeader("Accept", "application/vnd.github+json")
        try {
            req.Send()
        } catch {
            return {ok: false, error: "Could not reach GitHub. Check your internet connection."}
        }
        status := req.Status
        if (status = 404)
            return {ok: false, error: "No published release was found for " this.Repo "."}
        if (status = 403)
            return {ok: false, error: "GitHub rejected the request (rate limit or private repo)."}
        if (status != 200)
            return {ok: false, error: "GitHub returned HTTP " status " while checking for updates."}

        data := this.JsonParse(req.ResponseText)
        if !(data is Map)
            return {ok: false, error: "Unexpected response from GitHub."}

        tag := Trim(String(data.Get("tag_name", "")))
        version := RegExReplace(tag, "^[vV]")
        if (version = "" || !RegExMatch(version, "^\d+(?:\.\d+)*"))
            return {ok: false, error: "Latest release tag is not a valid version number."}

        rawNotes := String(data.Get("body", ""))
        notes := this.FormatChangelog(rawNotes)
        htmlUrl := String(data.Get("html_url", ""))
        zipUrl := this.PickZipUrl(data)
        if (zipUrl = "" || !this.IsAllowedDownloadUrl(zipUrl))
            return {ok: false, error: "No valid GitHub download URL was found for v" version "."}

        return {ok: true, version: version, tag: tag, notes: notes, zipUrl: zipUrl, htmlUrl: htmlUrl}
    }

    static PickZipUrl(data) {
        if (data.Has("assets") && data["assets"] is Array) {
            for asset in data["assets"] {
                if !(asset is Map)
                    continue
                name := StrLower(String(asset.Get("name", "")))
                dl := String(asset.Get("browser_download_url", ""))
                if (SubStr(name, -4) = ".zip" && this.IsAllowedDownloadUrl(dl))
                    return dl
            }
        }
        return String(data.Get("zipball_url", ""))
    }

    static IsAllowedDownloadUrl(url) {
        return RegExMatch(url, "i)^https://(?:github\.com|api\.github\.com|codeload\.github\.com|objects\.githubusercontent\.com)/") > 0
    }

    ; ---------- update download & safe install ----------

    static Apply(info) {
        if (IsSet(St) && St.HasOwnProp("busy") && St.busy) {
            this.Notice("Update Blocked", "Stop the macro before installing an update.")
            return
        }
        if A_IsCompiled {
            this.Notice("Manual Update Required", "Compiled builds must be updated manually.`n`nDownload v" info.version " from:`n" info.htmlUrl)
            if (info.htmlUrl != "" && RegExMatch(info.htmlUrl, "i)^https://github\.com/"))
                try Run info.htmlUrl
            return
        }
        if !this.IsAllowedDownloadUrl(info.zipUrl) {
            this.Notice("Update Blocked", "Refused to download from an untrusted URL.")
            return
        }

        stamp := A_TickCount
        workDir := EnvGet("TEMP") "\SFC_Update_" stamp
        zipPath := workDir "\release.zip"
        extDir := workDir "\extracted"
        try {
            DirCreate extDir
            LogLine("UPDATE: Downloading v" info.version "...")
            if !this.DownloadAndExtract(info.zipUrl, zipPath, extDir)
                throw Error("Failed to download or extract the update package.")

            srcRoot := this.FindExtractedRoot(extDir)
            if (srcRoot = "")
                throw Error("Update package does not contain App.ahk.")

            LogLine("UPDATE: Installing v" info.version " (keeping settings.ini & logs)...")
            this.CopyUpdateTree(srcRoot, A_ScriptDir)
            newAppVer := this.ReadAppVersionFromFile(A_ScriptDir "\App.ahk")
            if (newAppVer = "")
                newAppVer := APP_VERSION
            IniWrite info.version, IniPath(), "updates", "InstalledVersion"
            IniWrite newAppVer, IniPath(), "updates", "InstalledForAppVer"
            IniDeleteSafe(IniPath(), "updates", "SkipVersion")
            LogLine("UPDATE: Updated to v" info.version ". Restarting...")
            try DirDelete workDir, true
            Run '"' A_AhkPath '" /restart "' A_ScriptDir '\App.ahk"'
            ExitApp()
        } catch Error as e {
            LogLine("UPDATE ERROR: " e.Message)
            this.Notice("Update Failed", "Could not finish updating to v" info.version ":`n`n" e.Message "`n`nYour current version and settings were not wiped.")
        } finally {
            try DirDelete workDir, true
        }
    }

    static DownloadAndExtract(url, zipPath, extDir) {
        oldUrl := EnvGet("UPD_URL")
        oldZip := EnvGet("UPD_ZIP")
        oldExt := EnvGet("UPD_EXT")
        oldUa := EnvGet("UPD_UA")
        EnvSet "UPD_URL", url
        EnvSet "UPD_ZIP", zipPath
        EnvSet "UPD_EXT", extDir
        EnvSet "UPD_UA", this.UserAgent
        try {
            ps := "$ErrorActionPreference='Stop'; "
                . "[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12; "
                . "Invoke-WebRequest -Uri $env:UPD_URL -OutFile $env:UPD_ZIP -Headers @{'User-Agent'=$env:UPD_UA} -UseBasicParsing; "
                . "Expand-Archive -LiteralPath $env:UPD_ZIP -DestinationPath $env:UPD_EXT -Force"
            code := RunWait('powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "' ps '"', , "Hide")
            return code = 0 && FileExist(zipPath) != ""
        } finally {
            EnvSet "UPD_URL", oldUrl
            EnvSet "UPD_ZIP", oldZip
            EnvSet "UPD_EXT", oldExt
            EnvSet "UPD_UA", oldUa
        }
    }

    static FindExtractedRoot(extDir) {
        if FileExist(extDir "\App.ahk") {
            Loop Files, extDir, "D"
                return A_LoopFileFullPath
            return extDir
        }
        Loop Files, extDir "\*", "D" {
            if FileExist(A_LoopFileFullPath "\App.ahk")
                return A_LoopFileFullPath
        }
        return ""
    }

    static ShouldSkipRelative(rel) {
        norm := StrLower(StrReplace(rel, "/", "\"))
        if (norm = ".git" || InStr(norm, ".git\") = 1 || norm = ".gitignore")
            return true
        if (norm = "lib\config\settings.ini")
            return true
        if (norm = "lib\logs" || InStr(norm, "lib\logs\") = 1)
            return true
        SplitPath norm, &name
        if (name = "account.dat" || name = "webhook.dat" || name = "vip.dat")
            return true
        return false
    }

    static CopyUpdateTree(srcRoot, dstRoot) {
        Loop Files, srcRoot, "D"
            srcRoot := A_LoopFileFullPath
        prefixLen := StrLen(RTrim(srcRoot, "\")) + 1
        Loop Files, srcRoot "\*", "R" {
            rel := SubStr(A_LoopFileFullPath, prefixLen + 1)
            if this.ShouldSkipRelative(rel)
                continue
            dst := dstRoot "\" rel
            SplitPath dst, , &dstDir
            if !DirExist(dstDir)
                DirCreate dstDir
            FileCopy A_LoopFileFullPath, dst, true
        }
    }

    ; ---------- dialogs (dark monochrome theme) ----------

    static ShowPlaceholderNotice() {
        this.ShowDialog("Update Check", "Update repo not configured yet", "Current version: v" this.CurrentVersion() "`nSet Updater.Repo in lib\updater\Updater.ahk once your release repo exists.", this.PlaceholderChangelog, false)
    }

    static ShowPrompt(info) {
        curVer := this.CurrentVersion()
        this.ShowDialog("Update Available", "New version available: v" info.version, "Current version: v" curVer "  ->  Latest: v" info.version, info.notes, true, info)
    }

    static ShowDialog(title, heading, subtext, notes, canUpdate, info := 0) {
        if this.promptOpen
            return
        this.promptOpen := true

        dlg := Gui((IsObject(Ui.win) ? "+Owner" Ui.win.Hwnd " " : "") "-MinimizeBox -MaximizeBox", title)
        dlg.BackColor := "0A0A0C"
        dlg.MarginX := 0
        dlg.MarginY := 0
        try {
            DllCall("dwmapi\DwmSetWindowAttribute", "ptr", dlg.Hwnd, "uint", 20, "int*", 1, "uint", 4)
            DllCall("dwmapi\DwmSetWindowAttribute", "ptr", dlg.Hwnd, "uint", 35, "uint*", 0x000C0A0A, "uint", 4)
            DllCall("dwmapi\DwmSetWindowAttribute", "ptr", dlg.Hwnd, "uint", 36, "uint*", 0x00FFFFFF, "uint", 4)
        }

        dlg.SetFont("s12 Bold cFFFFFF", "Segoe UI")
        dlg.Add("Text", "x20 y16 w440 h24 Background0A0A0C", heading)
        dlg.SetFont("s8 Norm cA1A1AA", "Segoe UI")
        dlg.Add("Text", "x20 y42 w440 h30 Background0A0A0C", subtext)

        dlg.SetFont("s8 Bold c71717A", "Segoe UI")
        dlg.Add("Text", "x20 y78 w440 h16 Background0A0A0C", "CHANGELOG")
        AddBorderRect(dlg, 20, 96, 440, 174, "26262A")
        dlg.SetFont("s9 Norm cE4E4E7", "Segoe UI")
        box := dlg.Add("Edit", "x21 y97 w438 h172 +ReadOnly +Multi +VScroll -E0x200 +Background121215 cE4E4E7", StrReplace(notes, "`n", "`r`n"))

        closeDlg(*) {
            this.promptOpen := false
            dlg.Destroy()
        }
        onUpdate(*) {
            this.promptOpen := false
            dlg.Destroy()
            this.Apply(info)
        }
        onSkip(*) {
            IniWrite info.version, IniPath(), "updates", "SkipVersion"
            LogLine("UPDATE: Skipped v" info.version ".")
            this.promptOpen := false
            dlg.Destroy()
        }
        dlg.OnEvent("Close", closeDlg)
        dlg.OnEvent("Escape", closeDlg)

        if canUpdate {
            AddFlatButton(dlg, 20, 286, 132, 30, "Update now", true, onUpdate)
            AddFlatButton(dlg, 162, 286, 132, 30, "Skip v" info.version, false, onSkip)
            AddFlatButton(dlg, 304, 286, 156, 30, "Later", false, closeDlg)
        } else {
            AddFlatButton(dlg, 328, 286, 132, 30, "Close", true, closeDlg)
        }

        dlg.Show("w480 h332")
        try box.Focus()
    }

    static Notice(title, msg) {
        if IsObject(Ui.win)
            Ui.win.Opt("+OwnDialogs")
        MsgBox msg, title
    }

    ; ---------- version & changelog helpers ----------

    static CompareVersions(a, b) {
        pa := this.ParseVersionParts(a)
        pb := this.ParseVersionParts(b)
        maxLen := Max(pa.Length, pb.Length)
        Loop maxLen {
            va := A_Index <= pa.Length ? pa[A_Index] : 0
            vb := A_Index <= pb.Length ? pb[A_Index] : 0
            if (va > vb)
                return 1
            if (va < vb)
                return -1
        }
        return 0
    }

    static ParseVersionParts(v) {
        s := Trim(String(v))
        s := RegExReplace(s, "^[vV]")
        s := RegExReplace(s, "[-+].*$")
        parts := []
        for tok in StrSplit(s, ".") {
            if RegExMatch(tok, "^(\d+)", &m)
                parts.Push(Integer(m[1]))
            else
                parts.Push(0)
        }
        return parts
    }

    static FormatChangelog(raw) {
        s := StrReplace(StrReplace(String(raw), "`r`n", "`n"), "`r", "`n")
        s := RegExReplace(s, "s)<!--.*?-->", "")
        out := []
        for line in StrSplit(s, "`n") {
            t := Trim(line)
            if (t = "") {
                if (out.Length && out[out.Length] != "")
                    out.Push("")
                continue
            }
            if RegExMatch(t, "^#{1,6}\s+(.*)$", &m) {
                t := StrUpper(Trim(m[1]))
            } else if RegExMatch(t, "^[-*+]\s+(.*)$", &m) {
                t := "• " Trim(m[1])
            }
            t := RegExReplace(t, "\[([^\]]+)\]\([^)]+\)", "$1")
            t := StrReplace(t, "**", "")
            t := StrReplace(t, "__", "")
            t := StrReplace(t, "``", "")
            out.Push(t)
        }
        while (out.Length && out[out.Length] = "")
            out.Pop()
        text := ""
        for line in out
            text .= (text != "" ? "`n" : "") line
        text := Trim(text)
        if (text = "")
            return "(No changelog notes provided for this release.)"
        if (StrLen(text) > 4000)
            text := SubStr(text, 1, 3990) "`n... (truncated)"
        return text
    }

    ; ---------- minimal JSON parser (no external dependencies) ----------

    static JsonParse(text) {
        ctx := {s: String(text), pos: 1, len: StrLen(text)}
        this.JsonSkipWs(ctx)
        return this.JsonReadValue(ctx)
    }

    static JsonSkipWs(ctx) {
        while (ctx.pos <= ctx.len) {
            ch := SubStr(ctx.s, ctx.pos, 1)
            if (ch = " " || ch = "`t" || ch = "`r" || ch = "`n")
                ctx.pos += 1
            else
                break
        }
    }

    static JsonReadValue(ctx) {
        this.JsonSkipWs(ctx)
        if (ctx.pos > ctx.len)
            return ""
        ch := SubStr(ctx.s, ctx.pos, 1)
        if (ch = "{")
            return this.JsonReadObject(ctx)
        if (ch = "[")
            return this.JsonReadArray(ctx)
        if (ch = '"')
            return this.JsonReadString(ctx)
        if (SubStr(ctx.s, ctx.pos, 4) = "true") {
            ctx.pos += 4
            return true
        }
        if (SubStr(ctx.s, ctx.pos, 5) = "false") {
            ctx.pos += 5
            return false
        }
        if (SubStr(ctx.s, ctx.pos, 4) = "null") {
            ctx.pos += 4
            return ""
        }
        if RegExMatch(SubStr(ctx.s, ctx.pos), "^-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?", &m) {
            ctx.pos += StrLen(m[0])
            return Number(m[0])
        }
        throw Error("Invalid JSON at position " ctx.pos)
    }

    static JsonReadObject(ctx) {
        obj := Map()
        ctx.pos += 1
        this.JsonSkipWs(ctx)
        if (ctx.pos <= ctx.len && SubStr(ctx.s, ctx.pos, 1) = "}") {
            ctx.pos += 1
            return obj
        }
        while (ctx.pos <= ctx.len) {
            this.JsonSkipWs(ctx)
            if (SubStr(ctx.s, ctx.pos, 1) != '"')
                throw Error("Expected JSON key at position " ctx.pos)
            key := this.JsonReadString(ctx)
            this.JsonSkipWs(ctx)
            if (SubStr(ctx.s, ctx.pos, 1) != ":")
                throw Error("Expected ':' at position " ctx.pos)
            ctx.pos += 1
            obj[key] := this.JsonReadValue(ctx)
            this.JsonSkipWs(ctx)
            ch := SubStr(ctx.s, ctx.pos, 1)
            ctx.pos += 1
            if (ch = "}")
                return obj
            if (ch != ",")
                throw Error("Expected ',' or '}' at position " ctx.pos)
        }
        throw Error("Unterminated JSON object")
    }

    static JsonReadArray(ctx) {
        arr := []
        ctx.pos += 1
        this.JsonSkipWs(ctx)
        if (ctx.pos <= ctx.len && SubStr(ctx.s, ctx.pos, 1) = "]") {
            ctx.pos += 1
            return arr
        }
        while (ctx.pos <= ctx.len) {
            arr.Push(this.JsonReadValue(ctx))
            this.JsonSkipWs(ctx)
            ch := SubStr(ctx.s, ctx.pos, 1)
            ctx.pos += 1
            if (ch = "]")
                return arr
            if (ch != ",")
                throw Error("Expected ',' or ']' at position " ctx.pos)
        }
        throw Error("Unterminated JSON array")
    }

    static JsonReadString(ctx) {
        ctx.pos += 1
        out := ""
        while (ctx.pos <= ctx.len) {
            ch := SubStr(ctx.s, ctx.pos, 1)
            ctx.pos += 1
            if (ch = '"')
                return out
            if (ch != "\") {
                out .= ch
                continue
            }
            if (ctx.pos > ctx.len)
                throw Error("Unterminated JSON escape")
            esc := SubStr(ctx.s, ctx.pos, 1)
            ctx.pos += 1
            switch esc {
                case '"', '\', '/': out .= esc
                case 'b': out .= Chr(8)
                case 'f': out .= Chr(12)
                case 'n': out .= "`n"
                case 'r': out .= "`r"
                case 't': out .= "`t"
                case 'u':
                    hex := SubStr(ctx.s, ctx.pos, 4)
                    ctx.pos += 4
                    code := Integer("0x" hex)
                    if (code >= 0xD800 && code <= 0xDBFF && SubStr(ctx.s, ctx.pos, 2) = "\u") {
                        hex2 := SubStr(ctx.s, ctx.pos + 2, 4)
                        low := Integer("0x" hex2)
                        if (low >= 0xDC00 && low <= 0xDFFF) {
                            ctx.pos += 6
                            code := 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                        }
                    }
                    out .= Chr(code)
                default:
                    out .= esc
            }
        }
        throw Error("Unterminated JSON string")
    }
}

IniDeleteSafe(path, section, key) {
    try IniDelete path, section, key
}
