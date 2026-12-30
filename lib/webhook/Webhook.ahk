; Webhook.ahk - optional Discord alerts with a screenshot of the Roblox window.
; The webhook URL is stored DPAPI-encrypted outside the macro folder and is never logged.
; Screenshots are saved in the temp folder, sent, then deleted again.

Webhook.Purge()
OnExit((*) => Webhook.Purge())

class Webhook {
    static Path => SecureAccount.Dir "\webhook.dat"
    static Shots => EnvGet("TEMP") "\PresentDelivery\shots\" ProcessExist()
    static queue := []
    static last := Map()
    static lastStart := 0
    static lastHatch := 0
    static lastNote := 0
    static lastWatch := 0
    static lastHatchSeenAt := 0
    static confirmed := false    ; true once the "hatching works" message was sent during this stay at the egg
    static pumpFn := ""
    ; Rarities that only help to recognise a hatch screen. They are never posted, even if they are in HatchWords.
    static HatchQuiet := ["rare", "epic", "legendary", "mythic", "eternal"]
    ; A word only counts when at least this many pet label words (rarities and variants) are on screen too,
    ; so signs and name tags that happen to say "Ultimate" are ignored.
    static MinLabels := 2
    ; Parts of the game window that are read for hatch results, as fractions (x, y, w, h). Together they cover the
    ; whole pet grid but skip the stat panel on the left, which says "Secret Luck" all the time.
    static HatchSlices := [[0.00, 0.10, 1.00, 0.17], [0.18, 0.27, 0.82, 0.46], [0.00, 0.73, 1.00, 0.19]]
    ; OCR passes, tried in order: [upscale factor, contrast]. Contrast 0 = plain, 1 = soft contrast.
    static HatchPasses := [[3.5, 0], [3.5, 1], [5.0, 0]]

    static HasSaved() => FileExist(this.Path) != ""
    static Opt(name, default) => IniRead(IniPath(), "webhook", name, default)
    static On(name) => this.Opt(name, name = "Started" ? "0" : "1") != "0"
    static Valid(url) => RegExMatch(url, "i)^https://(?:ptb\.|canary\.)?(?:discord|discordapp)\.com/api/webhooks/\d+/[\w-]+$") > 0

    ; ---------- setup (called from the app window) ----------

    static Setup() {
        box := InputBox("Paste your Discord webhook URL (it stays hidden).`n`nAnyone who has it can post in your channel, so keep it private.", "Discord webhook", "Password w420 h170")
        if (box.Result != "OK")
            return
        url := Trim(box.Value)
        if InStr(A_Clipboard, "/api/webhooks/")
            A_Clipboard := ""
        if !this.Valid(url) {
            MsgBox "That is not a Discord webhook URL. Nothing was saved."
            return
        }
        try {
            this.Save(url)
            this.Defaults()
        } catch {
            MsgBox "Could not save the webhook. Nothing was changed."
            return
        }
        this.Test()
    }

    static Clear() {
        if this.HasSaved()
            FileDelete this.Path
        MsgBox "The webhook was removed from this PC. To stop it working for good, delete it in your Discord channel settings."
    }

    static Test() {
        url := this.Url()
        if (url = "") {
            MsgBox "No webhook is saved."
            return
        }
        shot := this.Capture("test")
        status := 0
        try status := this.SendNow(url, this.Build("Test message", "The webhook works. Macro alerts will show up here.", 0x5865F2, shot, ""))
        this.Discard(shot)
        MsgBox (status = 200 || status = 204) ? "Test sent. Check your Discord channel." : "Discord did not accept the test (HTTP " status "). Check the webhook URL."
    }

    ; writes the editable options into settings.ini the first time
    static Defaults() {
        defaults := Map(
            "Disconnect", "1", "Rejoin", "1", "RejoinFail", "1", "Empty", "1", "Hatch", "1", "Error", "1", "Axe", "1", "Focus", "1", "Warn", "1", "Started", "0", "Minigame", "1",
            "PingId", "", "HatchOk", "1", "HatchWords", "Secret|Supreme|Ultimate", "HatchScanSecs", "2", "HatchFuzzy", "1", "HatchDebug", "0",
            "BakeryStart", "1", "BakeryStop", "1", "BakeryCookie", "1", "BakeryRecord", "1", "BakeryDevReady", "1", "BakeryVipReady", "1", "BakeryVipSkip", "1", "BakeryKeepAlive", "1",
            "BakeryApproach", "1", "BakerySale", "1", "BakerySaleFail", "1", "BakeryTimeout", "1", "BakerySafety", "1", "BakeryOcrNote", "0", "BakeryRetry", "1",
            "StockingsStart", "1", "StockingsStop", "1", "StockingsArrowFix", "1", "StockingsOpened", "1", "StockingsDone", "1", "StockingsRefused", "1", "StockingsNoStart", "1",
            "GuardSweep", "1", "GuardAutoBind", "1"
        )
        for k, v in defaults {
            if (IniRead(IniPath(), "webhook", k, "`n") = "`n")
                IniWrite v, IniPath(), "webhook", k
        }
    }

    ; Flushes any queued webhook alerts synchronously (used right before script exit).
    static Flush(maxMs := 2500) {
        if !this.queue.Length
            return
        deadline := A_TickCount + maxMs
        while (this.queue.Length && A_TickCount < deadline) {
            this.Pump()
            Sleep 50
        }
    }

    ; ---------- events ----------

    ; key = option name in settings.ini; critical events ping PingId if one is set
    ; preShot = a screenshot that was already taken (the alert then owns the file and deletes it)
    ; throttleKey = optional separate cooldown bucket while still gated by On(key)
    static Event(key, title, text, color := 0x5865F2, shot := true, cooldownS := 30, critical := false, preShot := "", throttleKey := "") {
        taken := false
        path := ""
        tk := ""
        try {
            if !this.HasSaved() || !this.On(key)
                return
            tk := (throttleKey != "") ? throttleKey : key
            now := A_TickCount
            if (this.last.Has(tk) && now - this.last[tk] < cooldownS * 1000)
                return
            this.last[tk] := now
            path := preShot != "" ? preShot : (shot ? this.Capture(key) : "")
            content := ""
            id := this.Opt("PingId", "")
            if (critical && RegExMatch(id, "^\d{15,25}$"))
                content := "<@" id ">"
            item := this.Build(title, text, color, path, content)
            item.tries := 0
            item.due := 0
            item.live := false
            if (this.queue.Length >= 24) {
                dropIdx := 1
                for idx, q in this.queue {
                    if (q.HasOwnProp("key") && (q.key = "BakeryCookie" || q.key = "BakeryRetry")) {
                        dropIdx := idx
                        break
                    }
                }
                this.Drop(this.queue[dropIdx])
            }
            item.key := key
            this.queue.Push(item)
            taken := true
            LogLine("WEBHOOK: queued '" key "' (shot=" (path != "" ? "yes" : "no") ")")
            if !this.pumpFn {
                this.pumpFn := ObjBindMethod(this, "Pump")
                SetTimer this.pumpFn, 400
            }
        } catch Error as e {
            LogLine("WEBHOOK: Event(" key ") failed: " e.Message)
            if (tk != "")
                try this.last.Delete(tk)
        } finally {
            if !taken {
                this.Discard(preShot)
                this.Discard(path)
            }
        }
    }

    ; ---------- hatch watching ----------

    ; called about once a second while waiting at the egg; reads the hatch results every HatchScanSecs
    static WatchHatch() {
        try {
            if !this.HasSaved() || !this.On("Hatch")
                return
            ; this runs about once a second while waiting at the egg, so a long silence means a new stay at the egg
            if (A_TickCount - this.lastWatch > 90000)
                this.confirmed := false
            this.lastWatch := A_TickCount
            gap := Max(0.5, Number(this.Opt("HatchScanSecs", "2"))) * 1000
            if (A_TickCount - this.lastHatch < gap)
                return
            ; no point reading the screen while the alert cooldown is still running
            if (this.last.Has("Hatch") && A_TickCount - this.last["Hatch"] < 60000)
                return
            try {
                this.CheckHatch(false)
            } finally {
                this.lastHatch := A_TickCount
            }
        } catch Error as e {
            if (this.Opt("HatchDebug", "0") != "0")
                LogLine("WEBHOOK: hatch watch error: " e.Message)
        }
    }

    static RecentHatchSeen(maxAgeMs := 15000) {
        return this.lastHatchSeenAt > 0 && (A_TickCount - this.lastHatchSeenAt) <= maxAgeMs
    }

    ; Lightweight check for active pet hatch cards on screen (works even without a saved Discord webhook or during cooldowns).
    static ProbeHatching() {
        snap := this.Snap()
        if !snap
            return false
        pImg := 0
        if (!EnsureGdip() || DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", snap.hbm.ptr, "ptr", 0, "ptr*", &pImg) || !pImg)
            return false
        try {
            for pass in [[3.5, 0], [3.5, 1]] {
                text := ""
                for sl in this.HatchSlices {
                    try text .= this.OcrSlice(pImg, snap.w, snap.h, sl, pass[1], pass[2]) "`n"
                }
                if (this.HasActiveHatchText(text)) {
                    this.lastHatchSeenAt := A_TickCount
                    return true
                }
            }
        } finally {
            DllCall("gdiplus\GdipDisposeImage", "ptr", pImg)
        }
        return false
    }

    ; Test helper: reads the screen right now, ignores the timers and the cooldown, and logs what the OCR saw.
    ; Bind it to a key in App.ahk, for example:   F10::Webhook.ScanNow()
    static ScanNow() {
        try {
            this.CheckHatch(true)
        } catch Error as e {
            LogLine("WEBHOOK: scan failed: " e.Message)
        }
    }

    static CheckHatch(manual) {
        words := Trim(this.Opt("HatchWords", "Secret|Supreme|Ultimate"))
        if (words != "" && !RegExMatch(words, "^[\w |.'-]+$")) {
            if manual
                LogLine("WEBHOOK: HatchWords in settings.ini has unusual characters.")
            return
        }
        words := this.AlertWords(words)
        ; until the "hatching works" message went out, the quiet rarities are looked for as well (once per stay at the egg)
        quiet := ""
        if (manual || !this.confirmed) {
            for q in this.HatchQuiet
                quiet .= (quiet = "" ? "" : "|") q
        }
        ; one frozen copy of the window: it is read by the OCR and, on a match, it is also the screenshot
        ; that gets sent, so the alert shows the pets that were actually found
        snap := this.Snap()
        if !snap {
            if manual
                LogLine("WEBHOOK: scan skipped, Roblox is minimized or another window covers it.")
            return
        }
        debug := manual || this.Opt("HatchDebug", "0") != "0"
        r := this.Scan(snap, words, debug, quiet)
        ; status line at the first scan and then every 5 minutes, so the log shows the watch is alive and what it reads
        if (!debug && A_TickCount - this.lastNote > 300000) {
            this.lastNote := A_TickCount
            LogLine("WEBHOOK: hatch watch active, posting only '" words "'. Last scan read " r.seen " label words (hatching: " (r.seen >= this.MinLabels ? "yes" : "no") ") in " r.ms " ms.")
        }
        if (r.word = "" && r.quiet != "") {
            ; the first Rare/Epic/Legendary/Mythic/Eternal hatch: one message so you know hatching is being watched
            LogLine("WEBHOOK: hatching confirmed (saw '" r.quiet "', pass " r.pass ", " r.ms " ms)")
            shot := this.SavePng(snap, "hatchok")
            this.Event("HatchOk", "Hatching works", "The macro is watching the hatches: the first " StrTitle(r.quiet) " hatch was just spotted. From here on only " StrReplace(words, "|", ", ") " hatches are posted.", 0x3BA55D, true, manual ? 0 : 60, false, shot)
            this.confirmed := true
            return
        }
        if (r.word = "") {
            if debug
                LogLine("WEBHOOK: hatch scan finished in " r.ms " ms, hatching: " (r.seen >= this.MinLabels ? "yes" : "no") " (" r.seen " label words), nothing to post (" words ")")
            return
        }
        LogLine("WEBHOOK: hatch scan matched '" r.word "' (pass " r.pass ", " r.ms " ms)")
        if (manual && !this.HasSaved())
            LogLine("WEBHOOK: no webhook is saved, so nothing is sent.")
        shot := this.SavePng(snap, "hatch")
        this.Event("Hatch", "Hatch detected", "Spotted: " r.word, 0xF1C40F, true, manual ? 0 : 60, false, shot)
    }

    ; OCRs one frozen snapshot. Returns {word, pass, seen, ms}; word is "" when nothing matched.
    static Scan(snap, words, debug := false, quiet := "") {
        t0 := A_TickCount
        res := {word: "", quiet: "", pass: 0, seen: 0, ms: 0}
        pImg := 0
        if (!EnsureGdip() || DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", snap.hbm.ptr, "ptr", 0, "ptr*", &pImg) || !pImg)
            return res
        try {
            bestSeen := 0
            for pass in this.HatchPasses {
                pIdx := A_Index
                text := ""
                for sl in this.HatchSlices {
                    try {
                        text .= this.OcrSlice(pImg, snap.w, snap.h, sl, pass[1], pass[2]) "`n"
                    } catch Error as e {
                        if debug
                            LogLine("WEBHOOK: hatch OCR error: " e.Message)
                    }
                }
                seen := this.CountKnown(text, &hasBase)
                bestSeen := Max(bestSeen, seen)
                if (seen >= 3 || (seen >= this.MinLabels && hasBase))
                    this.lastHatchSeenAt := A_TickCount
                word := this.FindWords(text, words)
                note := ""
                if (word != "" && seen < this.MinLabels) {
                    note := " (ignored: no hatch screen around it)"
                    word := ""
                }
                if (quiet != "" && res.quiet = "" && seen >= this.MinLabels)
                    res.quiet := this.FindWords(text, quiet)
                if debug
                    LogLine(Format("WEBHOOK: hatch pass {} (x{}, contrast {}): {} label words, {}. Read: {}", pIdx, pass[1], pass[2], seen, (word != "" ? "MATCH " word : "no match") note,SubStr(RegExReplace(Trim(text), "\s*\R\s*", " | "), 1, 400)))
                res.pass := pIdx
                res.seen := bestSeen
                if (word != "") {
                    res.word := word
                    break
                }
                if (seen >= 8)
                    break    ; the labels were read fine and nothing rare is in them
                if (pIdx >= 2 && bestSeen < 3)
                    break    ; hardly any label words found, so this is probably not a hatch frame
            }
        } finally {
            DllCall("gdiplus\GdipDisposeImage", "ptr", pImg)
        }
        res.ms := A_TickCount - t0
        return res
    }

    ; Crops one slice (fractions of the image), upscales it and runs the OCR on it. Returns the text.
    static OcrSlice(pImg, imgW, imgH, frac, scale, contrast) {
        sx := Round(imgW * frac[1]), sy := Round(imgH * frac[2])
        sw := Round(imgW * frac[3]), sh := Round(imgH * frac[4])
        if (sw < 8 || sh < 8)
            return ""
        scale := Min(scale, (OCR.MaxImageDimension - 64) / Max(sw, sh))
        dw := Ceil(sw * scale), dh := Ceil(sh * scale), pad := 16
        pDst := 0, pGfx := 0, pAttr := 0
        if (DllCall("gdiplus\GdipCreateBitmapFromScan0", "int", dw + pad * 2, "int", dh + pad * 2, "int", 0, "int", 0x26200A, "ptr", 0, "ptr*", &pDst) || !pDst)
            return ""
        try {
            if (DllCall("gdiplus\GdipGetImageGraphicsContext", "ptr", pDst, "ptr*", &pGfx) || !pGfx)
                return ""
            DllCall("gdiplus\GdipSetInterpolationMode", "ptr", pGfx, "int", 7)
            DllCall("gdiplus\GdipGraphicsClear", "ptr", pGfx, "uint", 0xFFFFFFFF)
            if (contrast > 0 && !DllCall("gdiplus\GdipCreateImageAttributes", "ptr*", &pAttr) && pAttr) {
                gain := (contrast >= 2) ? 5.5 : 2.0
                bias := (contrast >= 2) ? -3.75 : -0.82
                cm := Buffer(100, 0)
                for row, wt in [0.299 * gain, 0.587 * gain, 0.114 * gain] {
                    off := (row - 1) * 20
                    NumPut("float", wt, "float", wt, "float", wt, cm, off)
                }
                NumPut("float", 1.0, cm, 72)
                NumPut("float", bias, "float", bias, "float", bias, cm, 80)
                NumPut("float", 1.0, cm, 96)
                DllCall("gdiplus\GdipSetImageAttributesColorMatrix", "ptr", pAttr, "int", 0, "int", 1, "ptr", cm, "ptr", 0, "int", 0)
            }
            DllCall("gdiplus\GdipDrawImageRectRectI", "ptr", pGfx, "ptr", pImg, "int", pad, "int", pad, "int", dw, "int", dh, "int", sx, "int", sy, "int", sw, "int", sh, "int", 2, "ptr", pAttr, "ptr", 0, "ptr", 0)
            DllCall("gdiplus\GdipDeleteGraphics", "ptr", pGfx), pGfx := 0
            return OCR.FromBitmap(pDst, {scale: 1}).Text
        } finally {
            if pAttr
                DllCall("gdiplus\GdipDisposeImageAttributes", "ptr", pAttr)
            if pGfx
                DllCall("gdiplus\GdipDeleteGraphics", "ptr", pGfx)
            if pDst
                DllCall("gdiplus\GdipDisposeImage", "ptr", pDst)
        }
    }

    ; ---------- matching the OCR text against the wanted words ----------

    static HasActiveHatchText(text) {
        hasBase := false
        total := this.CountKnown(text, &hasBase)
        return total >= 3 || (total >= this.MinLabels && hasBase)
    }

    ; the stat panel lines ("Secret Luck: x7.36"), egg pity bars ("Secret Pity ..."),
    ; shop signs ("Ultimate! (req. Prestige)"), and the game title ("Champions: Ultimate") must never count
    static StripHud(text) {
        text := RegExReplace(text, "i)\b[\w']+\s*:?\s*l[uv][ce]k\b", " ")
        text := RegExReplace(text, "i)\b[\w']+\s*:?\s*p[il1t]{1,2}t?[yv]\b", " ")
        text := RegExReplace(text, "i)\b(?:secret|supreme|ultimate)\b\s*!?\s*\(\s*req[^)\r\n]*\)?", " ")
        return RegExReplace(text, "i)\bchampions?\s*:?\s*ultimate\b", " ")
    }

    ; the wanted words minus the rarities that are never posted
    static AlertWords(words) {
        quiet := Map()
        for q in this.HatchQuiet
            quiet[this.Fold(q)] := 1
        out := ""
        for w in StrSplit(words, "|") {
            w := Trim(w)
            if (w != "" && !quiet.Has(this.Fold(w)))
                out .= (out = "" ? "" : "|") w
        }
        return out
    }

    ; lower-cases and merges look-alike characters (i/l/1/|/!, 0/o, 5/s) so small OCR slips still match
    static Fold(s) {
        s := StrLower(s)
        s := RegExReplace(s, "[i1|!]", "l")
        s := StrReplace(s, "0", "o")
        return StrReplace(s, "5", "s")
    }

    static Tokens(text) {
        text := this.StripHud(text)
        toks := []
        at := 1
        while (at := RegExMatch(text, "[A-Za-z0-9|!']+", &m, at)) {
            toks.Push(m[0])
            at += m.Len
        }
        return toks
    }

    ; edit distance between two short strings
    static Lev(a, b) {
        la := StrLen(a), lb := StrLen(b)
        prev := []
        Loop lb + 1
            prev.Push(A_Index - 1)
        Loop la {
            i := A_Index
            ca := SubStr(a, i, 1)
            cur := [i]
            Loop lb {
                j := A_Index
                cost := (ca = SubStr(b, j, 1)) ? 0 : 1
                cur.Push(Min(prev[j + 1] + 1, cur[j] + 1, prev[j] + cost))
            }
            prev := cur
        }
        return prev[lb + 1]
    }

    ; how many pet label words (rarities and variants) the text contains: tells us the OCR actually read the grid
    static CountKnown(text, &hasBase := false) {
        static known := 0
        if !IsObject(known) {
            known := Map()
            for w in ["common", "uncommon", "rare", "epic", "legendary", "mythic", "golden", "toxic", "shiny", "galaxy"]
                known[this.Fold(w)] := 2
            for w in ["eternal", "secret", "supreme", "ultimate", "divine"]
                known[this.Fold(w)] := 1
        }
        hasBase := false
        n := 0
        for t in this.Tokens(text) {
            if known.Has(ft := this.Fold(t)) {
                n += 1
                if (known[ft] = 2)
                    hasBase := true
            }
        }
        return n
    }

    ; returns the first wanted word found in the text, or "". Whole words only, so a player called
    ; "MythicKing" does not count. HatchFuzzy=1 also accepts one wrong letter in words of 6+ letters.
    static FindWords(text, words) {
        text := this.StripHud(text)
        flat := this.Fold(RegExReplace(text, "\s+", " "))
        toks := []
        for t in this.Tokens(text)
            toks.Push(this.Fold(t))
        fuzzy := (this.Opt("HatchFuzzy", "1") != "0")
        for w in StrSplit(words, "|") {
            w := Trim(w)
            if (w = "")
                continue
            fw := this.Fold(w)
            if InStr(w, " ") {
                if InStr(flat, fw)
                    return w
                continue
            }
            n := StrLen(fw)
            maxD := !fuzzy ? 0 : (n >= 9 ? 2 : (n >= 6 ? 1 : 0))
            for ft in toks {
                if (ft = fw)
                    return w
                if (maxD && Abs(StrLen(ft) - n) <= maxD && this.Lev(ft, fw) <= maxD)
                    return w
            }
        }
        return ""
    }

    ; ---------- building and sending ----------

    static Clean(text) {
        text := StrReplace(text, A_ScriptDir, "<macro folder>")
        text := StrReplace(text, EnvGet("USERPROFILE"), "<user folder>")
        return SubStr(text, 1, 1800)
    }

    static Json(s) {
        out := ""
        Loop Parse, s {
            c := A_LoopField
            n := Ord(c)
            if (c = '"')
                out .= '\"'
            else if (c = "\")
                out .= "\\"
            else if (n = 10)
                out .= "\n"
            else if (n = 13)
                continue
            else if (n < 32 || n > 126)
                out .= Format("\u{:04x}", n)
            else
                out .= c
        }
        return out
    }

    static Build(title, text, color, shot, content) {
        iso := FormatTime(A_NowUTC, "yyyy-MM-dd") "T" FormatTime(A_NowUTC, "HH:mm:ss") "Z"
        img := shot != "" ? ',"image":{"url":"attachment://shot.png"}' : ""
        ping := content != "" ? ',"content":"' content '"' : ""
        json := '{"username":"Present Delivery","allowed_mentions":{"parse":["users"]}' ping
            . ',"embeds":[{"title":"' this.Json(SubStr(title, 1, 200)) '","description":"' this.Json(this.Clean(text))
            . '","color":' color ',"timestamp":"' iso '","footer":{"text":"Present Delivery"}' img '}]}'
        if (shot = "")
            return {ctype: "application/json", data: json, shot: ""}

        b := "pd" Format("{:08x}{:08x}", Random(0, 0x7FFFFFFF), Random(0, 0x7FFFFFFF))
        head := this.Utf8("--" b "`r`n"
            . 'Content-Disposition: form-data; name="payload_json"' "`r`n"
            . "Content-Type: application/json`r`n`r`n" json "`r`n"
            . "--" b "`r`n"
            . 'Content-Disposition: form-data; name="files[0]"; filename="shot.png"' "`r`n"
            . "Content-Type: image/png`r`n`r`n")
        tail := this.Utf8("`r`n--" b "--`r`n")
        file := FileRead(shot, "RAW")
        arr := ComObjArray(0x11, head.Size + file.Size + tail.Size)
        pv := 0
        DllCall("oleaut32\SafeArrayAccessData", "ptr", ComObjValue(arr), "ptr*", &pv)
        DllCall("RtlMoveMemory", "ptr", pv, "ptr", head, "uptr", head.Size)
        DllCall("RtlMoveMemory", "ptr", pv + head.Size, "ptr", file, "uptr", file.Size)
        DllCall("RtlMoveMemory", "ptr", pv + head.Size + file.Size, "ptr", tail, "uptr", tail.Size)
        DllCall("oleaut32\SafeArrayUnaccessData", "ptr", ComObjValue(arr))
        return {ctype: "multipart/form-data; boundary=" b, data: arr, shot: shot}
    }

    static Utf8(text) {
        size := StrPut(text, "UTF-8") - 1
        buf := Buffer(size)
        StrPut(text, buf, size, "UTF-8")
        return buf
    }

    static OpenReq(url, item, async) {
        if !this.Valid(url)
            throw Error("bad webhook")
        req := ComObject("WinHttp.WinHttpRequest.5.1")
        req.Option[6] := false
        req.SetTimeouts(5000, 5000, 15000, 30000)
        req.Open("POST", url, async)
        req.SetRequestHeader("Content-Type", item.ctype)
        req.Send(item.data)
        return req
    }

    static SendNow(url, item) {
        req := this.OpenReq(url, item, false)
        return req.Status
    }

    ; runs from a timer: starts queued sends (one per 1.2s) and collects results
    static Pump() {
        for item in this.queue.Clone() {
            try {
                if !item.live {
                    if (A_TickCount >= item.due && A_TickCount - this.lastStart >= 1200) {
                        this.lastStart := A_TickCount
                        item.req := this.OpenReq(this.Url(), item, true)
                        item.started := A_TickCount
                        item.live := true
                    }
                } else if item.req.WaitForResponse(0) {
                    status := item.req.Status
                    if (status = 429 && item.tries < 3) {
                        wait := RegExMatch(item.req.ResponseText, '"retry_after"\s*:\s*([\d.]+)', &m) ? m[1] : 2
                        item.tries += 1
                        item.due := A_TickCount + Round(wait * 1000) + 300
                        item.live := false
                    } else {
                        if (status != 200 && status != 204)
                            LogLine("WARNING: Discord webhook failed (HTTP " status "). Check it in the app window.")
                        this.Drop(item)
                    }
                } else if (A_TickCount - item.started > 45000) {
                    LogLine("WEBHOOK: timed out waiting for Discord, dropped")
                    this.Drop(item)
                }
            } catch Error as e {
                LogLine("WEBHOOK: send error: " e.Message)
                this.Drop(item)
            }
        }
        if (!this.queue.Length && this.pumpFn) {
            SetTimer this.pumpFn, 0
            this.pumpFn := ""
        }
    }

    static Drop(item) {
        for i, q in this.queue {
            if (q = item) {
                this.queue.RemoveAt(i)
                break
            }
        }
        this.Discard(item.shot)
    }

    ; ---------- screenshots (Roblox window only, deleted after sending) ----------

    ; grabs the Roblox client area as {hbm, w, h}, or returns 0 when that is not safe (minimized, or another
    ; window covers part of it and would end up in the image)
    static Snap() {
        try {
            hwnd := 0
            try hwnd := HasMethod(ScriptRunner, "FindRobloxWindow") ? ScriptRunner.FindRobloxWindow(Cfg.window) : WinExist(Cfg.window)
            if (!hwnd && Cfg.window = "ahk_exe RobloxPlayerBeta.exe") {
                try {
                    for h in WinGetList("ahk_class WINDOWSCLIENT") {
                        try {
                            p := StrLower(WinGetProcessName("ahk_id " h))
                            if (RegExMatch(p, "^robloxplayer[a-z0-9_-]*\.exe$") && !RegExMatch(p, "(?:launcher|installer|crash)")) {
                                hwnd := h
                                break
                            }
                        }
                    }
                }
            }
            if (!hwnd || WinGetMinMax(hwnd) = -1)
                return 0
            WinGetClientPos &x, &y, &w, &h, hwnd
            if (w < 40 || h < 40)
                return 0
            for p in [[0.5, 0.5], [0.1, 0.1], [0.9, 0.1], [0.1, 0.9], [0.9, 0.9]] {
                pt := ((x + Round(w * p[1])) & 0xFFFFFFFF) | ((y + Round(h * p[2])) << 32)
                hit := DllCall("user32\WindowFromPoint", "int64", pt, "ptr")
                if (!hit || DllCall("user32\GetAncestor", "ptr", hit, "uint", 2, "ptr") != hwnd)
                    return 0
            }
            return {hbm: OCR.CreateHBitmap(x, y, w, h, 0, 1), w: w, h: h}
        }
        return 0
    }

    ; saves a snapshot as a PNG in the temp folder and returns its path ("" on failure)
    static SavePng(snap, label) {
        try {
            DirCreate this.Shots
            path := Format("{}\{}_{}.png", this.Shots, A_TickCount, RegExReplace(label, "\W"))
            return SaveHBitmapPng(snap.hbm, path) ? path : ""
        }
        return ""
    }

    static Capture(label) {
        snap := this.Snap()
        return snap ? this.SavePng(snap, label) : ""
    }

    static Discard(path) {
        if (path != "")
            try FileDelete path
    }

    static Purge() {
        try DirDelete this.Shots, true
    }

    ; ---------- storage (Windows DPAPI, same as the saved account) ----------

    static Save(url) {
        size := StrPut(url, "UTF-8") - 1
        plain := Buffer(size)
        StrPut(url, plain, size, "UTF-8")
        sealed := SecureAccount.Crypt("Crypt32\CryptProtectData", plain)
        SecureAccount.Wipe(plain.Ptr, plain.Size)
        DirCreate SecureAccount.Dir
        f := FileOpen(this.Path, "w")
        f.RawWrite(sealed)
        f.Close()
    }

    static Url() {
        if !this.HasSaved()
            return ""
        try {
            plain := SecureAccount.Crypt("Crypt32\CryptUnprotectData", FileRead(this.Path, "RAW"))
            url := StrGet(plain, plain.Size, "UTF-8")
            SecureAccount.Wipe(plain.Ptr, plain.Size)
            return this.Valid(url) ? url : ""
        }
        return ""
    }
}
