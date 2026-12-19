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

    ; uri is the roblox:// link produced by ParseVipLaunchUrl()
    static Join(uri) {
        cookie := "", original := ""
        try {
            cookie := this.Load()
            original := cookie
            placeId := RegExMatch(uri, "i)(?:[?&]|//)placeId=(\d+)", &m) ? m[1] : ""
            linkCode := RegExMatch(uri, "i)[?&](?:linkCode|privateServerLinkCode)=([\w-]+)", &m) ? m[1] : ""
            if RegExMatch(uri, "i)share_links\?code=([\w-]+)", &m) {
                res := this.Post("https://apis.roblox.com/sharelinks/v1/resolve-link", &cookie, '{"linkId":"' m[1] '","linkType":"Server"}')
                if (res.status != 200 || !RegExMatch(res.body, '"privateServerInviteData"\s*:\s*\{([^{}]*)\}', &d))
                    throw JoinError("Could not open the share link (HTTP " res.status ").")
                data := d[1]
                placeId := RegExMatch(data, '"placeId"\s*:\s*(\d+)', &m) ? m[1] : ""
                linkCode := RegExMatch(data, '"linkCode"\s*:\s*"([\w-]+)"', &m) ? m[1] : ""
            }
            if (placeId = "" || linkCode = "")
                throw JoinError("This VIP link cannot be used with a saved account.")

            page := this.Request("GET", "https://www.roblox.com/games/" placeId "?privateServerLinkCode=" linkCode, &cookie)
            if !RegExMatch(page.body, "joinPrivateGame\(\s*\d+\s*,\s*'([0-9a-fA-F-]{36})'", &m)
                throw JoinError("Roblox gave no server access (HTTP " page.status "). Check the account can join this VIP server.")
            accessCode := m[1]

            res := this.Post("https://auth.roblox.com/v1/authentication-ticket/", &cookie)
            ticket := ""
            try ticket := res.req.GetResponseHeader("rbx-authentication-ticket")
            if (res.status != 200 || ticket = "")
                throw JoinError("Login was refused (HTTP " res.status "). Set the account again in the app window.")

            place := "https://assetgame.roblox.com/game/PlaceLauncher.ashx?request=RequestPrivateGame&placeId=" placeId "&accessCode=" accessCode "&linkCode=" linkCode
            now := DateDiff(A_NowUTC, "19700101000000", "Seconds") * 1000
            launch := "roblox-player:1+launchmode:play+gameinfo:" ticket "+launchtime:" now "+placelauncherurl:" this.Encode(place)
                . "+browsertrackerid:" Random(10000000000, 99999999999) "+robloxLocale:en_us+gameLocale:en_us+channel:+LaunchExp:InApp"
            LogLine("Launching VIP server with the saved account...")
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
                try this.Save(cookie)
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
        size := StrPut(cookie, "UTF-8") - 1
        plain := Buffer(size)
        StrPut(cookie, plain, size, "UTF-8")
        sealed := this.Crypt("Crypt32\CryptProtectData", plain)
        this.Wipe(plain.Ptr, plain.Size)
        DirCreate this.Dir
        f := FileOpen(this.Path, "w")
        f.RawWrite(sealed)
        f.Close()
    }

    static Load() {
        plain := this.Crypt("Crypt32\CryptUnprotectData", FileRead(this.Path, "RAW"))
        cookie := StrGet(plain, plain.Size, "UTF-8")
        this.Wipe(plain.Ptr, plain.Size)
        return cookie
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

; SecureVip - optional saved VIP link, stored DPAPI-encrypted outside the macro folder
; (same %LOCALAPPDATA%\PresentDelivery folder and encryption helper as SecureAccount and Webhook).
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
        if (raw = "" || ParseVipLaunchUrl(raw) = "") {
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
