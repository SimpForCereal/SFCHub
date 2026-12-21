; SecureAccount.ahk - optional saved account for the VIP rejoin.
; Rules: the cookie is only ever held in local variables, sent only to the
; Roblox hosts allowed in Request(), stored only DPAPI-encrypted, never logged.

class JoinError extends Error {
}

class SecureAccount {
    ; kept outside the macro folder so zipping or sharing it never includes the login
    static Dir => EnvGet("LOCALAPPDATA") "\PresentDelivery"
    static Path => this.Dir "\account.dat"

    static HasSaved() => FileExist(this.Path) != ""

    static linking := false

    static Setup() {
        if IsSet(St) && St.HasOwnProp("busy") && St.busy {
            MsgBox "Stop the macro before changing the account."
            return
        }
        if this.linking
            return
        this.linking := true
        try {
            this.QuickLogin()
        } catch JoinError as e {
            MsgBox e.Message "`n`nNothing was saved."
        } catch Any {
            MsgBox "Could not sign in (network or Windows error). Nothing was saved."
        } finally {
            this.linking := false
        }
    }

    ; Roblox Quick Log In: no password or cookie is ever typed or pasted
    static QuickLogin() {
        cookie := ""
        res := this.Post("https://apis.roblox.com/auth-token-service/v1/login/create", &cookie, "{}")
        if (res.status != 200 || !RegExMatch(res.body, '"code"\s*:\s*"(\w+)"', &code)
            || !RegExMatch(res.body, '"privateKey"\s*:\s*"((?:\\.|[^"\\])+)"', &key))
            throw JoinError("Roblox did not give a login code (HTTP " res.status ").")
        if !this.WaitForApproval(code[1], key[1])
            return

        res := this.Post("https://auth.roblox.com/v2/login", &cookie, '{"ctype":"AuthToken","cvalue":"' code[1] '","password":"' key[1] '"}')
        if (res.status != 200 || cookie = "")
            throw JoinError("The code was approved but Roblox refused the login (HTTP " res.status ").")

        res := this.Request("GET", "https://users.roblox.com/v1/users/authenticated", &cookie)
        if (res.status != 200 || !RegExMatch(res.body, '"name"\s*:\s*"(\w+)"', &name)) {
            this.SignOut(cookie)
            throw JoinError("Could not confirm which account signed in.")
        }
        if (MsgBox("Signed in as " name[1] ". Save this account on this PC?", "Roblox account", "YesNo") != "Yes") {
            this.SignOut(cookie)
            return
        }
        old := ""
        if this.HasSaved()
            try old := this.Load()
        this.Save(cookie)
        if (old != "")
            this.SignOut(old)
        MsgBox "Saved. The VIP rejoin will now use " name[1] "."
    }

    static QuickLoginTo(targetPath) {
        cookie := ""
        res := this.Post("https://apis.roblox.com/auth-token-service/v1/login/create", &cookie, "{}")
        if (res.status != 200 || !RegExMatch(res.body, '"code"\s*:\s*"(\w+)"', &code)
            || !RegExMatch(res.body, '"privateKey"\s*:\s*"((?:\\.|[^"\\])+)"', &key))
            throw JoinError("Roblox did not give a login code (HTTP " res.status ").")
        if !this.WaitForApproval(code[1], key[1])
            return {ok: false, username: ""}

        res := this.Post("https://auth.roblox.com/v2/login", &cookie, '{"ctype":"AuthToken","cvalue":"' code[1] '","password":"' key[1] '"}')
        if (res.status != 200 || cookie = "")
            throw JoinError("The code was approved but Roblox refused the login (HTTP " res.status ").")

        res := this.Request("GET", "https://users.roblox.com/v1/users/authenticated", &cookie)
        if (res.status != 200 || !RegExMatch(res.body, '"name"\s*:\s*"(\w+)"', &name)) {
            this.SignOut(cookie)
            throw JoinError("Could not confirm which account signed in.")
        }
        if (MsgBox("Signed in as " name[1] ". Save this account on this PC?", "Roblox account", "YesNo") != "Yes") {
            this.SignOut(cookie)
            return {ok: false, username: ""}
        }
        old := ""
        if FileExist(targetPath)
            try old := this.LoadFrom(targetPath)
        this.SaveTo(targetPath, cookie)
        if (old != "")
            this.SignOut(old)
        MsgBox "Saved. This slot will now use " name[1] "."
        return {ok: true, username: name[1]}
    }

    ; shows the code and waits; true once approved, false if the user cancels
    static WaitForApproval(code, key) {
        base := "https://apis.roblox.com/auth-token-service/v1/login/"
        state := {cancel: false}
        cancel := (*) => state.cancel := true
        win := Gui("+AlwaysOnTop -MinimizeBox -MaximizeBox", "Roblox Quick Log In")
        win.SetFont("s9", "Segoe UI")
        win.Add("Text", "x10 w300 Center", "On a device already signed in to your account,`nopen Settings > Quick Log In and enter:")
        win.SetFont("s24 Bold")
        win.Add("Text", "x10 w300 Center", code)
        win.SetFont("s9 Norm")
        label := win.Add("Text", "x10 w300 h32 Center", "Waiting for approval...")
        win.Add("Text", "x10 w300 Center", "Never send this code to anyone.")
        win.Add("Button", "x110 w100", "Cancel").OnEvent("Click", cancel)
        win.OnEvent("Close", cancel)
        win.OnEvent("Escape", cancel)
        win.Show("w320")

        approved := false
        failures := 0
        deadline := A_TickCount + 300000
        try {
            while (!state.cancel) {
                Loop 12 {
                    if state.cancel
                        break
                    Sleep 250
                }
                if state.cancel
                    break
                if (A_TickCount > deadline)
                    throw JoinError("The code expired. Click Set account to get a new one.")
                status := 0, body := ""
                try {
                    empty := ""
                    res := this.Post(base "status", &empty, '{"code":"' code '","privateKey":"' key '"}')
                    status := res.status, body := res.body
                }
                if (status = 400)
                    throw JoinError("The code expired or was cancelled.")
                if (status != 200 || !RegExMatch(body, '"status"\s*:\s*"(\w+)"', &m)) {
                    if (++failures >= 5)
                        throw JoinError("Lost contact with Roblox while waiting.")
                    continue
                }
                failures := 0
                if (m[1] = "Validated") {
                    approved := true
                    break
                }
                if (m[1] = "Cancelled")
                    throw JoinError("The login was declined on the other device.")
                if (m[1] = "UserLinked")
                    label.Value := "Code entered. Now approve it on that device."
            }
        } finally {
            win.Destroy()
            if !approved {
                try {
                    empty := ""
                    this.Post(base "cancel", &empty, '{"code":"' code '"}')
                }
            }
        }
        return approved
    }

    ; ends that login session on Roblox's side
    static SignOut(cookie) {
        try
            return this.Post("https://auth.roblox.com/v2/logout", &cookie, "{}").status = 200
        return false
    }

    static Forget() {
        if !this.HasSaved() {
            MsgBox "No Roblox account is saved on this PC."
            return
        }
        signedOut := false
        try signedOut := this.SignOut(this.Load())
        FileDelete this.Path
        MsgBox signedOut ? "Account removed and signed out." : "Account removed from this PC, but Roblox did not confirm the sign-out. You can log out all sessions in Roblox's security settings."
    }

    static ForgetAt(targetPath, quiet := false) {
        if !FileExist(targetPath) {
            if !quiet
                MsgBox "No Roblox account is saved for this slot."
            return false
        }
        signedOut := false
        try signedOut := this.SignOut(this.LoadFrom(targetPath))
        try FileDelete targetPath
        if !quiet
            MsgBox signedOut ? "Account removed and signed out." : "Account removed from this PC, but Roblox did not confirm the sign-out. You can log out all sessions in Roblox's security settings."
        return true
    }

    ; uri is the roblox:// link produced by VipUrl.Parse()
    static Join(uri) {
        return this.JoinWithCookie(uri, this.Path)
    }

    static JoinWithCookie(uri, cookiePath) {
        cookie := "", original := ""
        try {
            cookie := this.LoadFrom(cookiePath)
            original := cookie
            placeId := RegExMatch(uri, "i)(?:[?&]|//)placeId=(\d+)", &m) ? m[1] : ""
            linkCode := RegExMatch(uri, "i)[?&](?:linkCode|privateServerLinkCode)=([\w-]+)", &m) ? m[1] : ""
            if RegExMatch(uri, "i)share_links\?code=([\w-]+)", &m) {
                res := this.Post("https://apis.roblox.com/sharelinks/v1/resolve-link", &cookie, '{"linkId":"' m[1] '","linkType":"Server"}')
                if (res.status != 200)
                    throw JoinError("Could not open the share link (HTTP " res.status ").")
                data := RegExMatch(res.body, '"privateServerInviteData"\s*:\s*\{([^{}]*)\}', &d) ? d[1] : res.body
                placeId := RegExMatch(data, '"placeId"\s*:\s*"?(\d+)"?', &m) ? m[1] : ""
                linkCode := RegExMatch(data, '"linkCode"\s*:\s*"([\w-]+)"', &m) ? m[1] : ""
                if (placeId = "" || linkCode = "")
                    throw JoinError("Could not read private server details from share link (HTTP " res.status ").")
            }
            if (placeId = "" || linkCode = "")
                throw JoinError("This VIP link cannot be used with a saved account.")

            page := this.Request("GET", "https://www.roblox.com/games/" placeId "?privateServerLinkCode=" linkCode, &cookie)
            if (page.status = 401 || page.status = 403)
                throw JoinError("Saved login refused by Roblox (HTTP " page.status "). Re-link this account in Session Guard.")
            accessCode := ""
            if RegExMatch(page.body, "i)joinPrivateGame\(\s*\d+\s*,\s*'([0-9a-f-]{36})'", &m)
                accessCode := m[1]
            else if RegExMatch(page.body, 'i)\\?"accessCode\\?"\s*:\s*\\?"([0-9a-f-]{36})\\?"', &m)
                accessCode := m[1]
            else if RegExMatch(page.body, 'i)data-access-code\s*=\s*"([0-9a-f-]{36})"', &m)
                accessCode := m[1]
            if (accessCode = "")
                LogLine("Note: No accessCode in VIP page HTML (HTTP " page.status ") — falling back to direct linkCode launcher.")

            res := this.Post("https://auth.roblox.com/v1/authentication-ticket/", &cookie)
            ticket := ""
            try ticket := res.req.GetResponseHeader("rbx-authentication-ticket")
            if (res.status != 200 || ticket = "")
                throw JoinError("Login ticket refused (HTTP " res.status "). Re-link this account in Session Guard.")

            if (accessCode != "")
                place := "https://assetgame.roblox.com/game/PlaceLauncher.ashx?request=RequestPrivateGame&placeId=" placeId "&accessCode=" accessCode "&linkCode=" linkCode
            else
                place := "https://assetgame.roblox.com/game/PlaceLauncher.ashx?request=RequestPrivateGame&placeId=" placeId "&linkCode=" linkCode
            now := DateDiff(A_NowUTC, "19700101000000", "Seconds") * 1000
            launch := "roblox-player:1+launchmode:play+gameinfo:" ticket "+launchtime:" now "+placelauncherurl:" this.Encode(place)
                . "+browsertrackerid:" Random(10000000000, 99999999999) "+robloxLocale:en_us+gameLocale:en_us+channel:+LaunchExp:InApp"
            LogLine("Launching VIP server with saved account" (accessCode != "" ? " (accessCode)." : " (linkCode fallback)."))
            try Run launch
            catch
                throw JoinError("Windows could not start Roblox.")
            return true
        } catch JoinError as e {
            LogLine("ERROR: " e.Message)
        } catch Any {
            ; no error details here on purpose: they could contain the login ticket
            LogLine("ERROR: Saved account launch failed (network or Windows error).")
        } finally {
            if (original != "" && cookie != original)
                try this.SaveTo(cookiePath, cookie)
        }
        return false
    }

    static Allowed(url) => RegExMatch(url, "i)^https://(www|auth|users|apis)\.roblox\.com/") > 0

    ; redirects are followed by hand so the cookie can never leave the allowed hosts
    static Request(method, url, &cookie, csrf := "", body := "") {
        Loop 4 {
            if !this.Allowed(url)
                throw JoinError("Blocked a request to a non-Roblox address.")
            req := ComObject("WinHttp.WinHttpRequest.5.1")
            req.Option[6] := false
            req.SetTimeouts(5000, 5000, 10000, 10000)
            req.Open(method, url, false)
            if (cookie != "")
                req.SetRequestHeader("Cookie", ".ROBLOSECURITY=" cookie)
            req.SetRequestHeader("Referer", "https://www.roblox.com/")
            req.SetRequestHeader("Origin", "https://www.roblox.com")
            if (csrf != "")
                req.SetRequestHeader("X-CSRF-TOKEN", csrf)
            if (body != "") {
                req.SetRequestHeader("Content-Type", "application/json")
                req.Send(body)
            } else
                req.Send()
            status := req.Status
            ; Roblox sometimes replaces the cookie; keep the newest one
            try {
                if RegExMatch(req.GetAllResponseHeaders(), "im)^Set-Cookie:\s*\.ROBLOSECURITY=(_\|WARNING:[^;\r\n]+)", &m)
                    cookie := m[1]
            }
            if (method = "GET" && status >= 300 && status < 400) {
                target := req.GetResponseHeader("Location")
                if (SubStr(target, 1, 1) = "/" && RegExMatch(url, "^https://[^/]+", &o))
                    target := o[0] target
                url := target
                continue
            }
            return {status: status, body: req.ResponseText, req: req}
        }
        throw JoinError("Too many redirects from Roblox.")
    }

    ; POST that answers Roblox's one-time CSRF token challenge
    static Post(url, &cookie, body := "") {
        res := this.Request("POST", url, &cookie, "", body)
        if (res.status = 403) {
            token := ""
            try token := res.req.GetResponseHeader("x-csrf-token")
            if (token != "")
                res := this.Request("POST", url, &cookie, token, body = "" ? "{}" : body)
        }
        return res
    }

    static Encode(text) {
        out := ""
        Loop Parse, text
            out .= RegExMatch(A_LoopField, "^[A-Za-z0-9_.~-]$") ? A_LoopField : Format("%{:02X}", Ord(A_LoopField))
        return out
    }

    ; Windows DPAPI: only this Windows user on this PC can decrypt the file
    static Save(cookie) {
        this.SaveTo(this.Path, cookie)
    }

    static SaveTo(targetPath, cookie) {
        size := StrPut(cookie, "UTF-8") - 1
        plain := Buffer(size)
        StrPut(cookie, plain, size, "UTF-8")
        sealed := this.Crypt("Crypt32\CryptProtectData", plain)
        this.Wipe(plain.Ptr, plain.Size)
        SplitPath targetPath, , &dir
        if !DirExist(dir)
            DirCreate dir
        f := FileOpen(targetPath, "w")
        f.RawWrite(sealed)
        f.Close()
    }

    static Load() {
        return this.LoadFrom(this.Path)
    }

    static LoadFrom(targetPath) {
        plain := this.Crypt("Crypt32\CryptUnprotectData", FileRead(targetPath, "RAW"))
        cookie := StrGet(plain, plain.Size, "UTF-8")
        this.Wipe(plain.Ptr, plain.Size)
        return cookie
    }

    ; Fetches the Roblox username for a saved cookie file without logging or exposing the cookie.
    static FetchUsernameFromCookieFile(cookiePath) {
        if !FileExist(cookiePath)
            return ""
        cookie := "", original := ""
        try {
            cookie := this.LoadFrom(cookiePath)
            original := cookie
            res := this.Request("GET", "https://users.roblox.com/v1/users/authenticated", &cookie)
            if (res.status = 200 && RegExMatch(res.body, '"name"\s*:\s*"(\w+)"', &name))
                return name[1]
        } catch Any {
            ; no error details logged on purpose
        } finally {
            if (original != "" && cookie != original)
                try this.SaveTo(cookiePath, cookie)
        }
        return ""
    }

    static Wipe(ptr, size) => DllCall("ntdll\RtlZeroMemory", "ptr", ptr, "uptr", size)

    static Crypt(fn, input) {
        inBlob := Buffer(2 * A_PtrSize, 0)
        outBlob := Buffer(2 * A_PtrSize, 0)
        NumPut("uint", input.Size, inBlob)
        NumPut("ptr", input.Ptr, inBlob, A_PtrSize)
        if !DllCall(fn, "ptr", inBlob, "ptr", 0, "ptr", 0, "ptr", 0, "ptr", 0, "uint", 1, "ptr", outBlob)
            throw JoinError("Windows could not read the saved account. Set it again in the app window.")
        size := NumGet(outBlob, 0, "uint")
        ptr := NumGet(outBlob, A_PtrSize, "ptr")
        result := Buffer(size)
        DllCall("ntdll\RtlMoveMemory", "ptr", result, "ptr", ptr, "uptr", size)
        this.Wipe(ptr, size)
        DllCall("LocalFree", "ptr", ptr)
        return result
    }
}

; VipUrl - shared Roblox VIP link parsing, redirect resolution, and masking
class VipUrl {
    static ResolveRedirect(url) {
        cur := url
        Loop 3 {
            try {
                req := ComObject("WinHttp.WinHttpRequest.5.1")
                req.Option[6] := false
                req.SetTimeouts(3000, 3000, 5000, 5000)
                req.Open("GET", cur, false)
                req.Send()
                status := req.Status
                if (status >= 300 && status < 400) {
                    loc := Trim(req.GetResponseHeader("Location"))
                    if (loc = "")
                        break
                    cur := loc
                    if RegExMatch(cur, "i)^roblox(-player)?://")
                        return cur
                    if (SubStr(cur, 1, 1) = "/")
                        cur := "https://www.roblox.com" cur
                    continue
                }
                break
            } catch {
                break
            }
        }
        return cur
    }

    static Parse(raw, allowHttp := true) {
        s := Trim(String(raw))
        if (s = "")
            return ""
        if RegExMatch(s, "i)^roblox(-player)?://")
            return s
        if RegExMatch(s, "i)^https?://(?:www\.|web\.)?roblox\.com/games/(\d+).*?[?&](?:privateServerLinkCode|linkCode)=([A-Za-z0-9_-]+)", &m)
            return "roblox://experiences/start?placeId=" m[1] "&linkCode=" m[2]
        if RegExMatch(s, "i)^https?://(?:www\.|web\.)?roblox\.com/share(?:-links)?\?", &_) {
            if RegExMatch(s, "i)[?&]code=([A-Za-z0-9_-]+)", &cm) {
                linkType := "Server"
                if RegExMatch(s, "i)[?&]type=([A-Za-z]+)", &tm)
                    linkType := tm[1]
                return "roblox://navigation/share_links?code=" cm[1] "&type=" linkType
            }
        }
        if (allowHttp && RegExMatch(s, "i)^https?://ro\.blox\.com/\S+")) {
            resolved := this.ResolveRedirect(s)
            if (resolved != "" && resolved != s)
                return this.Parse(resolved, false)
        }
        return ""
    }

    static Mask(uri) {
        return RegExReplace(uri, "i)(code=)([A-Za-z0-9_-]{6})[A-Za-z0-9_-]+", "$1$2...")
    }
}

; SecureVip - legacy single-slot VIP storage (kept for migration/backwards compat)
class SecureVip {
    static Path => SecureAccount.Dir "\vip.dat"

    static HasSaved() => FileExist(this.Path) != ""

    static Setup() {
        box := InputBox("Paste your Roblox VIP link (it stays hidden).`n`nUse a roblox.com VIP/share link, ro.blox.com link, or roblox:// URI.", "Roblox VIP link", "Password w420 h170")
        if (box.Result != "OK")
            return
        raw := Trim(box.Value)
        if (raw != "" && Trim(A_Clipboard) = raw)
            A_Clipboard := ""
        if (raw = "" || VipUrl.Parse(raw) = "") {
            MsgBox "That is not a valid Roblox VIP link. Nothing was saved."
            return
        }
        try {
            this.Save(raw)
        } catch {
            MsgBox "Could not save the VIP link. Nothing was changed."
            return
        }
        LogLine("VIP link saved encrypted on this PC (GUILess direct launch).")
    }

    static Clear() {
        if this.HasSaved() {
            FileDelete this.Path
            LogLine("VIP link cleared (disconnects will pause macro).")
        }
    }

    static Save(raw) {
        val := Trim(String(raw))
        if (val = "") {
            this.Clear()
            return
        }
        size := StrPut(val, "UTF-8") - 1
        if (size <= 0)
            return
        plain := Buffer(size)
        StrPut(val, plain, size, "UTF-8")
        sealed := SecureAccount.Crypt("Crypt32\CryptProtectData", plain)
        SecureAccount.Wipe(plain.Ptr, plain.Size)
        DirCreate SecureAccount.Dir
        f := FileOpen(this.Path, "w")
        f.RawWrite(sealed)
        f.Close()
    }

    static Load() {
        if !this.HasSaved()
            return ""
        try {
            plain := SecureAccount.Crypt("Crypt32\CryptUnprotectData", FileRead(this.Path, "RAW"))
            if (plain.Size = 0)
                return ""
            val := StrGet(plain, plain.Size, "UTF-8")
            SecureAccount.Wipe(plain.Ptr, plain.Size)
            return Trim(val)
        }
        return ""
    }
}

; ReconnectAccounts - multi-account registry stored outside the macro folder.
; Cookies and VIP links are DPAPI-encrypted per account; accounts.ini stores only
; non-secret settings (name, enabled, rejoinOn276, boundHwnd, useForPD).
class ReconnectAccounts {
    static Dir => SecureAccount.Dir "\accounts"
    static Ini => this.Dir "\accounts.ini"
    static linking := false
    static nameTried := Map()

    static EnsureDir() {
        if !DirExist(this.Dir)
            DirCreate this.Dir
    }

    static CookiePath(id) => this.Dir "\" id ".cookie.dat"
    static VipPath(id) => this.Dir "\" id ".vip.dat"

    static HasCookie(id) => FileExist(this.CookiePath(id)) != ""
    static HasVip(id) => FileExist(this.VipPath(id)) != ""

    static MigrateLegacy() {
        if FileExist(this.Ini)
            return
        hasLegacyCookie := FileExist(SecureAccount.Path) != ""
        hasLegacyVip := FileExist(SecureVip.Path) != ""
        legacyIniVip := ""
        try legacyIniVip := Trim(IniRead(IniPath(), "reconnect", "VipLink", ""))
        if (!hasLegacyCookie && !hasLegacyVip && legacyIniVip = "")
            return
        this.EnsureDir()
        id := "acct_1"
        if hasLegacyCookie {
            try FileCopy SecureAccount.Path, this.CookiePath(id), false
        }
        if hasLegacyVip {
            try FileCopy SecureVip.Path, this.VipPath(id), false
        } else if (legacyIniVip != "") {
            try {
                this.SaveVip(id, legacyIniVip)
                IniDelete IniPath(), "reconnect", "VipLink"
            }
        }
        rejoin276 := 0
        try rejoin276 := Integer(IniRead(IniPath(), "reconnect", "RejoinOn276", "0")) ? 1 : 0
        IniWrite id, this.Ini, "meta", "Order"
        IniWrite "Account 1", this.Ini, id, "Name"
        IniWrite 1, this.Ini, id, "Enabled"
        IniWrite rejoin276, this.Ini, id, "RejoinOn276"
        IniWrite 0, this.Ini, id, "BoundHwnd"
        IniWrite 1, this.Ini, id, "UseForPD"
        try LogLine("Migrated existing saved account/VIP link to multi-account slot 'Account 1'.")
    }

    static List() {
        this.MigrateLegacy()
        out := []
        if !FileExist(this.Ini)
            return out
        orderStr := Trim(IniRead(this.Ini, "meta", "Order", ""))
        if (orderStr = "")
            return out
        for rawId in StrSplit(orderStr, ",") {
            id := Trim(rawId)
            if (id = "" || !RegExMatch(id, "^[A-Za-z0-9_-]+$"))
                continue
            out.Push(this.ReadRecord(id))
        }
        return out
    }

    static ReadRecord(id) {
        hwndRaw := Trim(IniRead(this.Ini, id, "BoundHwnd", "0"))
        hwnd := RegExMatch(hwndRaw, "^\d+$") ? Integer(hwndRaw) : 0
        return {
            id: id,
            name: IniRead(this.Ini, id, "Name", id),
            enabled: IniRead(this.Ini, id, "Enabled", "1") != "0",
            rejoinOn276: IniRead(this.Ini, id, "RejoinOn276", "0") != "0",
            boundHwnd: hwnd,
            useForPD: IniRead(this.Ini, id, "UseForPD", "0") != "0",
            hasCookie: this.HasCookie(id),
            hasVip: this.HasVip(id)
        }
    }

    static Get(id) {
        if (id = "" || !FileExist(this.Ini))
            return 0
        if (IniRead(this.Ini, id, "Name", "`n") = "`n")
            return 0
        return this.ReadRecord(id)
    }

    static SaveOrder(ids) {
        this.EnsureDir()
        s := ""
        for id in ids
            s .= (s != "" ? "," : "") id
        IniWrite s, this.Ini, "meta", "Order"
    }

    static Add(name := "") {
        this.EnsureDir()
        existing := this.List()
        ids := []
        used := Map()
        for a in existing {
            ids.Push(a.id)
            used[a.id] := true
        }
        n := existing.Length + 1
        while used.Has("acct_" n)
            n += 1
        id := "acct_" n
        if (Trim(name) = "")
            name := "Account " n
        isFirst := (existing.Length = 0)
        ids.Push(id)
        this.SaveOrder(ids)
        IniWrite Trim(name), this.Ini, id, "Name"
        IniWrite 1, this.Ini, id, "Enabled"
        IniWrite 0, this.Ini, id, "RejoinOn276"
        IniWrite 0, this.Ini, id, "BoundHwnd"
        IniWrite (isFirst ? 1 : 0), this.Ini, id, "UseForPD"
        return this.ReadRecord(id)
    }

    static Remove(id) {
        if (id = "" || !FileExist(this.Ini))
            return false
        try SecureAccount.ForgetAt(this.CookiePath(id), true)
        try if FileExist(this.VipPath(id))
            FileDelete this.VipPath(id)
        try IniDelete this.Ini, id
        ids := []
        for a in this.List() {
            if (a.id != id)
                ids.Push(a.id)
        }
        this.SaveOrder(ids)
        return true
    }

    static Rename(id, name) {
        name := Trim(String(name))
        if (id = "" || name = "")
            return false
        this.EnsureDir()
        IniWrite name, this.Ini, id, "Name"
        IniWrite 1, this.Ini, id, "NameChecked"
        return true
    }

    ; One-time lookup for saved cookies whose slot still has a default "Account N" label.
    static ResolveDefaultNames() {
        changed := false
        for acct in this.List() {
            if !acct.hasCookie
                continue
            if !RegExMatch(acct.name, "^Account \d+$")
                continue
            if (IniRead(this.Ini, acct.id, "NameChecked", "0") = "1")
                continue
            if this.nameTried.Has(acct.id)
                continue
            this.nameTried[acct.id] := true
            username := SecureAccount.FetchUsernameFromCookieFile(this.CookiePath(acct.id))
            if (username != "") {
                this.Rename(acct.id, username)
                changed := true
            }
        }
        return changed
    }

    static SetEnabled(id, val) {
        this.EnsureDir()
        IniWrite (val ? 1 : 0), this.Ini, id, "Enabled"
    }

    static SetRejoin276(id, val) {
        this.EnsureDir()
        IniWrite (val ? 1 : 0), this.Ini, id, "RejoinOn276"
    }

    static SetBoundHwnd(id, hwnd) {
        this.EnsureDir()
        IniWrite (hwnd ? hwnd : 0), this.Ini, id, "BoundHwnd"
    }

    static SetUseForPD(id, val := true) {
        for a in this.List() {
            if (a.id = id)
                IniWrite (val ? 1 : 0), this.Ini, a.id, "UseForPD"
            else if val
                IniWrite 0, this.Ini, a.id, "UseForPD"
        }
    }

    static SaveVip(id, raw) {
        val := Trim(String(raw))
        if (val = "") {
            this.ClearVip(id)
            return
        }
        size := StrPut(val, "UTF-8") - 1
        if (size <= 0)
            return
        plain := Buffer(size)
        StrPut(val, plain, size, "UTF-8")
        sealed := SecureAccount.Crypt("Crypt32\CryptProtectData", plain)
        SecureAccount.Wipe(plain.Ptr, plain.Size)
        this.EnsureDir()
        f := FileOpen(this.VipPath(id), "w")
        f.RawWrite(sealed)
        f.Close()
    }

    static LoadVip(id) {
        path := this.VipPath(id)
        if !FileExist(path)
            return ""
        try {
            plain := SecureAccount.Crypt("Crypt32\CryptUnprotectData", FileRead(path, "RAW"))
            if (plain.Size = 0)
                return ""
            val := StrGet(plain, plain.Size, "UTF-8")
            SecureAccount.Wipe(plain.Ptr, plain.Size)
            return Trim(val)
        }
        return ""
    }

    static ClearVip(id) {
        path := this.VipPath(id)
        if FileExist(path)
            try FileDelete path
    }

    static SetupVip(id) {
        acct := this.Get(id)
        if !acct
            return false
        box := InputBox("Paste Roblox VIP link for " acct.name " (hidden).`n`nUse a roblox.com VIP/share link, ro.blox.com link, or roblox:// URI.", "VIP link — " acct.name, "Password w420 h170")
        if (box.Result != "OK")
            return false
        raw := Trim(box.Value)
        if (raw != "" && Trim(A_Clipboard) = raw)
            A_Clipboard := ""
        if (raw = "" || VipUrl.Parse(raw) = "") {
            MsgBox "That is not a valid Roblox VIP link. Nothing was saved."
            return false
        }
        try {
            this.SaveVip(id, raw)
            return true
        } catch {
            MsgBox "Could not save the VIP link. Nothing was changed."
            return false
        }
    }

    static SetupCookie(id) {
        acct := this.Get(id)
        if !acct || this.linking
            return false
        this.linking := true
        try {
            res := SecureAccount.QuickLoginTo(this.CookiePath(id))
            if res.ok {
                if (RegExMatch(acct.name, "^Account \d+$") && res.username != "")
                    this.Rename(id, res.username)
                else
                    IniWrite 1, this.Ini, id, "NameChecked"
                if this.nameTried.Has(id)
                    this.nameTried.Delete(id)
                return true
            }
        } catch JoinError as e {
            MsgBox e.Message "`n`nNothing was saved."
        } catch Any {
            MsgBox "Could not sign in (network or Windows error). Nothing was saved."
        } finally {
            this.linking := false
        }
        return false
    }

    static ForgetCookie(id) {
        ok := SecureAccount.ForgetAt(this.CookiePath(id), false)
        if ok {
            try IniDelete this.Ini, id, "NameChecked"
            if this.nameTried.Has(id)
                this.nameTried.Delete(id)
        }
        return ok
    }

    static Launch(id) {
        acct := this.Get(id)
        if !acct
            return {ok: false, existingPids: Map(), msg: "Account not found."}
        raw := this.LoadVip(id)
        if (raw = "")
            return {ok: false, existingPids: Map(), msg: "No VIP link saved for " acct.name "."}
        uri := VipUrl.Parse(raw)
        if (uri = "")
            return {ok: false, existingPids: Map(), msg: "Invalid VIP link for " acct.name "."}
        existingPids := Map()
        try {
            for hwnd in WinGetList("ahk_exe RobloxPlayerBeta.exe")
                existingPids[WinGetPID("ahk_id " hwnd)] := true
        }
        if this.HasCookie(id) {
            ok := SecureAccount.JoinWithCookie(uri, this.CookiePath(id))
            return {ok: ok, existingPids: existingPids, msg: ok ? "Launching " acct.name " with saved account..." : "Saved account launch failed for " acct.name "."}
        }
        try {
            LogLine("Launching " acct.name " GUILess URI: " VipUrl.Mask(uri))
            Run uri
            return {ok: true, existingPids: existingPids, msg: "Launching " acct.name " via direct Roblox URI..."}
        } catch Error as e {
            return {ok: false, existingPids: existingPids, msg: "Failed to launch Roblox URI: " e.Message}
        }
    }
}
