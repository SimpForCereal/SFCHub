#Requires AutoHotkey v2.0
#SingleInstance Force
; ============================================================================
;  Stockings.ahk - standalone Frozen Stocking opener for Rebirth Champions:
;  Ultimate. Runs as its own AutoHotkey v2 process via ScriptRunner alongside
;  other macros and cooperates with SessionGuard busy locks.
;
;  Flow:
;    1) If "Stop Opening" is already active, wait until it finishes.
;    2) Click the left-sidebar "Remote" button (if Remote Machines is not open).
;    3) Ensure the "Event" tab (candy-cane icon, 4th tab) is active.
;    4) Scroll down inside Remote Machines until the "Stockings" row is visible,
;       then click its green "Open" button.
;    5) Verify the Stockings modal header reads "Frozen Stocking":
;         - If not, click the left arrow (<-) ONCE and re-check.
;         - Never open if it still does not confirm Frozen Stocking.
;    6) Click "Open All" (or "Open 1" when OpenAll=0).
;    7) Wait while "Stop Opening" is shown, then repeat after RetrySec
;       when AutoLoop=1 (or exit cleanly when AutoLoop=0).
; ============================================================================

CoordMode "Mouse", "Screen"
SendMode "Event"
SetKeyDelay -1, -1
SetMouseDelay 10
DllCall("SetThreadDpiAwarenessContext", "ptr", -4, "ptr")

global APP_ROOT := FileExist(A_ScriptDir "\App.ahk") ? A_ScriptDir : ResolveParent(A_ScriptDir, 2)

#Include %A_ScriptDir%\..\core\ScriptRunner.ahk
#Include %A_ScriptDir%\..\ocr\OCR.ahk
#Include %A_ScriptDir%\..\account\SecureAccount.ahk
#Include %A_ScriptDir%\..\webhook\Webhook.ahk

global Cfg := LoadStockingsSettings()
global StatePath := ScriptRunner.StockingsStatePath
global StopFlag := ScriptRunner.StockingsStopFlag
global PauseFlag := ScriptRunner.StockingsPauseFlag
global Stats := {phase: "starting", runs: 0, opened: 0, arrowFixes: 0, lastStatus: "—"}
global Frames := []
global FrameSeq := 0
global DirReset := false
global RunT0 := A_TickCount

class StockingsStop extends Error {
}

EnsureDir(ScriptRunner.IpcDir)
OnExit(OnStockingsExit)
WriteState()
LogLine(Format("Stockings macro started (PID {}, OpenAll={}, AutoLoop={}, RetrySec={}s, Trace={}).", ProcessExist(), Cfg.openAll, Cfg.autoLoop, Cfg.retrySec, Cfg.trace))
try Webhook.Event("StockingsStart", "Stockings started", Format("OpenAll={} | AutoLoop={} | RetrySec={}s | MaxArrowClicks={}", Cfg.openAll ? "ON" : "OFF", Cfg.autoLoop ? "ON" : "OFF", Cfg.retrySec, Cfg.maxArrowClicks), 0x5865F2, false, 0)

try {
    RunStockingsLoop()
} catch StockingsStop {
    LogLine("Stockings macro stopped by request.")
} catch Error as e {
    Stats.phase := "error"
    Stats.lastStatus := "Error"
    WriteState()
    LogLine("ERROR: Stockings stopped: " e.Message)
    try Webhook.Event("Error", "Stockings macro stopped", e.Message, 0xED4245, true, 0, true)
    try Webhook.Flush(2500)
} finally {
    FlushFrames()
    ScriptRunner.ClearScriptState("stockings")
    try Webhook.Event("StockingsStop", "Stockings session recap", Format("Runs: {} | Opened: {} | Arrow fixes: {} | Last: {}", Stats.runs, Stats.opened, Stats.arrowFixes, Stats.lastStatus), 0x71717A, false, 0)
    try Webhook.Flush(2500)
}
ExitApp()

; -------------------------------------------------------------- main loop --

RunStockingsLoop() {
    global Cfg, Stats
    Loop {
        CheckFlags()
        Cfg := LoadStockingsSettings()

        ; If already opening stockings, just monitor until it stops
        if IsStopOpeningVisible() {
            LogLine("Already opening stockings — waiting until finished.")
            Stats.phase := "opening"
            Stats.lastStatus := "Opening"
            WriteState()
            ScriptRunner.SetScriptBusy("stockings", false, 0)
            WaitWhileOpening()
            if !Cfg.autoLoop {
                Stats.lastStatus := "Done"
                WriteState()
                LogLine("Opening finished (AutoLoop is OFF) — stopping.")
                return
            }
            WaitBeforeRetry(Cfg.retrySec)
            continue
        }

        ScriptRunner.WaitForGuard(30000, () => FileExist(StopFlag) != "")
        ScriptRunner.SetScriptBusy("stockings", true, 0)
        EnsureRobloxFocus()

        Stats.phase := "opening_ui"
        WriteState()
        result := RunOneOpenCycle()
        FlushFrames()
        ScriptRunner.SetScriptBusy("stockings", false, 0)

        if (result = "opened") {
            Stats.runs += 1
            Stats.opened += 1
            Stats.lastStatus := "Opened"
            Stats.phase := "opening"
            WriteState()
            WaitWhileOpening()
        } else if (result = "wrong_stocking") {
            Stats.runs += 1
            Stats.lastStatus := "Not Frozen"
            Stats.phase := "error"
            WriteState()
            LogLine("Stopped so the wrong stocking is never opened.")
            return
        } else if (result = "no_start") {
            Stats.runs += 1
            Stats.lastStatus := "No start"
            Stats.phase := "waiting"
            WriteState()
            if !Cfg.autoLoop
                return
        } else {
            Stats.runs += 1
            Stats.lastStatus := result
            Stats.phase := "waiting"
            WriteState()
            if !Cfg.autoLoop
                return
        }

        if !Cfg.autoLoop {
            LogLine("Cycle complete (AutoLoop is OFF) — stopping.")
            return
        }
        WaitBeforeRetry(Cfg.retrySec)
    }
}

RunOneOpenCycle() {
    global Stats

    ; 1) Ensure Stockings modal is open directly, or open via Remote Machines
    if !IsStockingsModalOpen() {
        if !OpenRemoteMachines()
            return "no_remote"
        if !EnsureEventTab()
            return "no_event_tab"
        if !ClickStockingsOpenRow()
            return "no_stockings_row"
        if !WaitStockingsModal(2500) {
            LogLine("WARNING: Stockings modal did not appear after clicking Open.")
            CaptureFrame("stockings_modal_miss")
            return "no_modal"
        }
    } else {
        LogLine("Stockings modal is already open.")
    }

    CaptureFrame("stockings_modal_open")

    ; 2) Verify Frozen Stocking is selected; if not, click the left arrow ONCE
    ver := EnsureFrozenStockingSelected()
    if !ver {
        CloseStockingsModal()
        return "wrong_stocking"
    }

    ; 3) Click Open All (or Open 1)
    if Cfg.openAll {
        btn := FindOpenAllButton()
        LogLine(Format("Clicking Open All ({}) at ({:.4f}, {:.4f})...", btn.src, btn.x, btn.y))
        CaptureFrame("before_open_all")
        ClickClientFrac(btn.x, btn.y)
    } else {
        btn := FindOpen1Button()
        LogLine(Format("Clicking Open 1 ({}) at ({:.4f}, {:.4f})...", btn.src, btn.x, btn.y))
        CaptureFrame("before_open_1")
        ClickClientFrac(btn.x, btn.y)
    }

    ; 4) Confirm opening started (Stop Opening button appears for Open All)
    if Cfg.openAll {
        tEnd := A_TickCount + 2200
        while (A_TickCount < tEnd) {
            CheckFlags()
            if IsStopOpeningVisible() {
                LogLine("Confirmed opening started (Stop Opening visible).")
                CaptureFrame("opening_started")
                try Webhook.Event("StockingsOpened", "Stockings: Opening started", "Confirmed 'Open All' started on Frozen Stocking.", 0x3BA55D, true, 30)
                return "opened"
            }
            SleepCheck(150)
        }
        LogLine("WARNING: Clicked Open All, but 'Stop Opening' did not appear (maybe not enough coins).")
        CaptureFrame("open_all_no_start")
        try Webhook.Event("StockingsNoStart", "Stockings: Open All did not start", "'Stop Opening' never appeared (probably not enough coins yet).", 0xFAA61A, false, 120)
        if IsStockingsModalOpen()
            CloseStockingsModal()
        return "no_start"
    }

    SleepCheck(600)
    CaptureFrame("after_open_1")
    return "opened"
}

; ---------------------------------------------------- UI navigation steps --

OpenRemoteMachines() {
    if IsRemoteMachinesOpen()
        return true
    Loop 3 {
        CheckFlags()
        EnsureRobloxFocus()
        LogLine(Format("Clicking Remote button at ({:.4f}, {:.4f})...", Cfg.remoteBtnX, Cfg.remoteBtnY))
        ClickClientFrac(Cfg.remoteBtnX, Cfg.remoteBtnY)
        tEnd := A_TickCount + 1400
        while (A_TickCount < tEnd) {
            SleepCheck(120)
            if IsRemoteMachinesOpen() {
                CaptureFrame("remote_open")
                return true
            }
        }
        LogLine("Remote Machines did not open — retrying (" A_Index "/3)...")
        CaptureFrame("remote_miss_" A_Index)
    }
    LogLine("ERROR: Could not open Remote Machines.")
    return false
}

EnsureEventTab() {
    if IsEventTabActive() {
        LogLine("Remote Machines is already on the Event tab.")
        return true
    }
    Loop 2 {
        CheckFlags()
        LogLine(Format("Clicking Event tab (candy cane) at ({:.4f}, {:.4f})...", Cfg.eventTabX, Cfg.eventTabY))
        ClickClientFrac(Cfg.eventTabX, Cfg.eventTabY)
        SleepCheck(400)
        CaptureFrame("event_tab_" A_Index)
        if IsEventTabActive() {
            LogLine("Event tab active.")
            return true
        }
    }
    LogLine("WARNING: Could not confirm Event tab via OCR — continuing anyway.")
    return true
}

ClickStockingsOpenRow() {
    ; First check if Stockings is already visible without scrolling
    hit := FindStockingsOpenButton()
    if hit {
        LogLine(Format("Found Stockings Open button ({}) at ({:.4f}, {:.4f}).", hit.src, hit.x, hit.y))
        CaptureFrame("before_stockings_open")
        ClickClientFrac(hit.x, hit.y)
        return true
    }

    hwnd := ScriptRunner.FindRobloxWindow(Cfg.window)
    if !hwnd
        return false

    thumbBefore := FindRemoteScrollbarThumb()
    if Cfg.trace
        LogLine(thumbBefore ? Format("TRACE Scrollbar thumb at ({:.4f}, {:.4f}) span=({:.4f}..{:.4f})", thumbBefore.x, thumbBefore.y, thumbBefore.y0, thumbBefore.y1) : "TRACE Scrollbar thumb not detected.")

    ; 1) Move into the list with a small wiggle so Roblox registers hover, then try wheel scroll
    MoveClientFracWithWiggle(0.48, 0.50)
    Loop 5 {
        CheckFlags()
        Click "WheelDown"
        SleepCheck(45)
    }
    SleepCheck(250)
    hit := FindStockingsOpenButton()
    if hit {
        LogLine(Format("Found Stockings Open button ({}) at ({:.4f}, {:.4f}) after wheel scroll.", hit.src, hit.x, hit.y))
        CaptureFrame("before_stockings_open")
        ClickClientFrac(hit.x, hit.y)
        return true
    }

    thumbAfterWheel := FindRemoteScrollbarThumb()
    wheelMoved := (thumbBefore && thumbAfterWheel && thumbAfterWheel.y > thumbBefore.y + 0.015)

    ; 2) If wheel scrolled, keep scrolling down a bit more to reach bottom
    if wheelMoved {
        LogLine(Format("Wheel scroll moved thumb ({:.4f} -> {:.4f}) — continuing to bottom.", thumbBefore.y, thumbAfterWheel.y))
        Loop 4 {
            CheckFlags()
            if !IsRemoteMachinesOpen()
                return false
            MoveClientFracWithWiggle(0.48, 0.50)
            Loop 5 {
                CheckFlags()
                Click "WheelDown"
                SleepCheck(40)
            }
            SleepCheck(250)
            hit := FindStockingsOpenButton()
            if hit {
                LogLine(Format("Found Stockings Open button ({}) at ({:.4f}, {:.4f}) after wheel {}.", hit.src, hit.x, hit.y, A_Index))
                CaptureFrame("before_stockings_open")
                ClickClientFrac(hit.x, hit.y)
                return true
            }
        }
    } else {
        LogLine("Wheel scroll did not move Remote Machines list — dragging scrollbar thumb down.")
    }

    ; 3) Drag the dark scrollbar thumb directly to the bottom (works even when wheel events are ignored)
    if !IsRemoteMachinesOpen()
        return false
    thumb := FindRemoteScrollbarThumb()
    if thumb {
        DragClientFrac(thumb.x, thumb.y, thumb.x, 0.675, 10)
        SleepCheck(300)
        CaptureFrame("after_scrollbar_drag")
        hit := FindStockingsOpenButton()
        if hit {
            LogLine(Format("Found Stockings Open button ({}) at ({:.4f}, {:.4f}) after scrollbar drag.", hit.src, hit.x, hit.y))
            CaptureFrame("before_stockings_open")
            ClickClientFrac(hit.x, hit.y)
            return true
        }
        ; Try dragging once more slightly further in case thumb started partway down
        thumb2 := FindRemoteScrollbarThumb()
        if (thumb2 && thumb2.y < 0.61) {
            DragClientFrac(thumb2.x, thumb2.y, thumb2.x, 0.690, 10)
            SleepCheck(300)
            CaptureFrame("after_scrollbar_drag_2")
            hit := FindStockingsOpenButton()
            if hit {
                LogLine(Format("Found Stockings Open button ({}) at ({:.4f}, {:.4f}) after 2nd scrollbar drag.", hit.src, hit.x, hit.y))
                CaptureFrame("before_stockings_open")
                ClickClientFrac(hit.x, hit.y)
                return true
            }
        }
    } else {
        LogLine("WARNING: Could not find scrollbar thumb to drag.")
    }

    LogLine("WARNING: Could not locate Stockings row in Remote Machines.")
    CaptureFrame("stockings_row_miss")
    return false
}

EnsureFrozenStockingSelected() {
    global Stats
    txt := ReadStockingBannerText()
    if IsFrozenStockingText(txt) {
        LogLine("Confirmed Frozen Stocking selected ([" txt "]).")
        return true
    }

    ; Retry OCR once in case the pop-in animation had not settled yet
    if (Trim(txt) = "") {
        SleepCheck(250)
        txt := ReadStockingBannerText()
        if IsFrozenStockingText(txt) {
            LogLine("Confirmed Frozen Stocking selected ([" txt "]).")
            return true
        }
    }

    maxClicks := Max(1, Round(Cfg.maxArrowClicks))
    startTxt := txt != "" ? txt : "<blank>"
    Loop maxClicks {
        CheckFlags()
        ; Re-detect the left arrow fresh before every click because its X position
        ; shifts with the stocking name width (e.g. Chocolate=0.382, Basic=0.406, Frozen=0.396).
        arrow := FindStockingLeftArrow()
        LogLine(Format("Banner reads [{}] — not Frozen Stocking. Clicking left arrow {}/{} ({}) at ({:.4f}, {:.4f}).", txt != "" ? txt : "<blank>", A_Index, maxClicks, arrow.src, arrow.x, arrow.y))
        if (A_Index = 1)
            CaptureFrame("before_left_arrow")
        ClickClientFrac(arrow.x, arrow.y)
        Stats.arrowFixes += 1
        SleepCheck(420)
        CaptureFrame("after_left_arrow_" A_Index)

        txt := ReadStockingBannerText()
        if IsFrozenStockingText(txt) {
            LogLine("Confirmed Frozen Stocking after " A_Index " left click(s) ([" txt "]).")
            try Webhook.Event("StockingsArrowFix", "Stockings: Corrected to Frozen", Format("Saw '{}', clicked <- {} time(s), confirmed '{}'.", startTxt, A_Index, txt), 0x3498DB, true, 15)
            return true
        }
        if (Trim(txt) = "") {
            SleepCheck(250)
            txt := ReadStockingBannerText()
            if IsFrozenStockingText(txt) {
                LogLine("Confirmed Frozen Stocking after " A_Index " left click(s) ([" txt "]).")
                try Webhook.Event("StockingsArrowFix", "Stockings: Corrected to Frozen", Format("Saw '{}', clicked <- {} time(s), confirmed '{}'.", startTxt, A_Index, txt), 0x3498DB, true, 15)
                return true
            }
        }
    }

    LogLine("ERROR: Still not Frozen Stocking after " maxClicks " left arrow clicks (last read [" txt "]) — refusing to open.")
    try Webhook.Event("StockingsRefused", "Stockings: Refused non-Frozen!", Format("Started on '{}', hit <- {} time(s), last read '{}'. Stopped so wrong stocking isn't opened.", startTxt, maxClicks, txt != "" ? txt : "<blank>"), 0xED4245, true, 0, true)
    try Webhook.Flush(2500)
    return false
}

WaitWhileOpening() {
    t0 := A_TickCount
    while IsStopOpeningVisible() {
        CheckFlags()
        SleepCheck(1200)
    }
    el := (A_TickCount - t0) // 1000
    LogLine("Stocking opening stopped (Stop Opening disappeared after " el "s).")
    if (el >= 3)
        try Webhook.Event("StockingsDone", "Stockings: Opening finished", Format("'Stop Opening' cleared after {}m {}s.", el // 60, Mod(el, 60)), 0x5865F2, false, 30)
}

WaitBeforeRetry(sec) {
    global Stats
    if (sec <= 0)
        return
    Stats.phase := "waiting"
    WriteState()
    LogLine("Waiting " sec "s before next check...")
    tEnd := A_TickCount + sec * 1000
    while (A_TickCount < tEnd) {
        CheckFlags()
        Sleep 250
    }
}

WaitStockingsModal(timeoutMs := 2500) {
    tEnd := A_TickCount + timeoutMs
    while (A_TickCount < tEnd) {
        CheckFlags()
        if IsStockingsModalOpen() {
            SleepCheck(220)
            return true
        }
        SleepCheck(120)
    }
    return false
}

CloseStockingsModal() {
    if !IsStockingsModalOpen()
        return
    ClickClientFrac(0.706, 0.275)
    SleepCheck(350)
}

; ----------------------------------------------------- OCR & pixel checks --

IsRemoteMachinesOpen() {
    hwnd := ScriptRunner.FindRobloxWindow(Cfg.window)
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        txt := OcrRectPadded(Round(cx + cw * 0.29), Round(cy + ch * 0.23), Round(cw * 0.42), Round(ch * 0.48), 2.0, 16)
        if RegExMatch(txt, "i)(?:remote\s*[.,\-_]?\s*mach|winter\s*shop|wint[e3o]r\s*(?:rewards|tickets)|snowball|christmas\s*(?:backpack|tree|prestige)|bakery\s*(?:helper|index)|elf\s*(?:tutel|craft)|santa\s*pass)")
            return true
        if Cfg.trace
            LogLine("TRACE RemoteMachines miss [" RegExReplace(txt, "[\r\n]+", " | ") "]")
    }
    return false
}

IsEventTabActive() {
    hwnd := ScriptRunner.FindRobloxWindow(Cfg.window)
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        txt := OcrRectPadded(Round(cx + cw * 0.29), Round(cy + ch * 0.23), Round(cw * 0.42), Round(ch * 0.48), 2.0, 16)
        if RegExMatch(txt, "i)(?:christmas|snowball|wint[e3o]r|bakery|stock[il1]n|elf|elves|santa|tutel)")
            return true
        if Cfg.trace
            LogLine("TRACE EventTab miss [" RegExReplace(txt, "[\r\n]+", " | ") "]")
    }
    return false
}

IsStockingsModalOpen() {
    hwnd := ScriptRunner.FindRobloxWindow(Cfg.window)
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        ; Note: Windows OCR skips the heavily outlined "Stockings" title, so check
        ; the "Open 1 / Open All" labels and the blue sub-header banner instead.
        lblTxt := OcrRectPadded(Round(cx + cw * 0.32), Round(cy + ch * 0.56), Round(cw * 0.36), Round(ch * 0.07), 2.5, 16)
        if RegExMatch(lblTxt, "i)open\s*(?:1|all)")
            return true
        hdrTxt := OcrRectPadded(Round(cx + cw * 0.30), Round(cy + ch * 0.302), Round(cw * 0.40), Round(ch * 0.062), 2.5, 20)
        if RegExMatch(hdrTxt, "i)(?:fr[o0]z[e3]n|st[o0]ck[il1]n)")
            return true
        if Cfg.trace
            LogLine("TRACE StockingsModal miss lbl=[" RegExReplace(lblTxt, "[\r\n]+", " | ") "] hdr=[" RegExReplace(hdrTxt, "[\r\n]+", " | ") "]")
    }
    return false
}

ReadStockingBannerText() {
    hwnd := ScriptRunner.FindRobloxWindow(Cfg.window)
    if !hwnd
        return ""
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        rx := Round(cx + cw * 0.30), ry := Round(cy + ch * 0.302)
        rw := Round(cw * 0.40), rh := Round(ch * 0.062)
        txt := Trim(RegExReplace(OcrRectPadded(rx, ry, rw, rh, 2.5, 20), "[\r\n]+", " "))
        if IsFrozenStockingText(txt)
            return txt
        txt2 := Trim(RegExReplace(OcrRectPadded(rx, ry, rw, rh, 3.0, 20), "[\r\n]+", " "))
        if IsFrozenStockingText(txt2)
            return txt2
        return txt != "" ? txt : txt2
    }
    return ""
}

IsFrozenStockingText(txt) {
    return RegExMatch(String(txt), "i)fr[o0]z[e3]n") > 0
}

IsStopOpeningVisible() {
    hwnd := ScriptRunner.FindRobloxWindow(Cfg.window)
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        txt := OcrRectPadded(Round(cx + cw * 0.36), Round(cy + ch * 0.92), Round(cw * 0.28), Round(ch * 0.08), 2.5, 16)
        ; OCR reads "Stop Opening" without a space ("StopOpening") at 800x600.
        if RegExMatch(txt, "i)stop\s*open[il1]n")
            return true
    }
    return false
}

; Finds the green "Open" button for the "Stockings" row inside Remote Machines.
; Windows OCR often skips the stylized red "Stockings" title itself, so we combine:
;   1) Direct OCR hit on "Stockings" / "get elves",
;   2) Row anchored between "Bakery Index" and "Elf Crafting" (+ red icon verify),
;   3) Fallback red stocking icon + green Open button check at the bottom-scroll slot.
FindStockingsOpenButton() {
    hwnd := ScriptRunner.FindRobloxWindow(Cfg.window)
    if !hwnd || !EnsureGdip()
        return 0
    try {
        if (WinGetMinMax(hwnd) = -1)
            return 0
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
    } catch {
        return 0
    }
    rx := Round(cx + cw * 0.31), ry := Round(cy + ch * 0.30)
    rw := Max(4, Round(cw * 0.28)), rh := Max(4, Round(ch * 0.40))
    res := OcrRectResult(rx, ry, rw, rh, 2.5, 16)
    directY := -1, bakeryIndexY := -1, elfCraftingY := -1
    if IsObject(res) {
        for lineObj in res.obj.Lines {
            lineTxt := ""
            for wd in lineObj.Words
                lineTxt .= wd.Text " "
            lineTxt := Trim(lineTxt)
            if (lineObj.Words.Length = 0)
                continue
            sumY := 0
            for wd in lineObj.Words
                sumY += wd.y + wd.h / 2
            fy := (ry + (sumY / lineObj.Words.Length - res.pad) / res.sc - cy) / ch

            if (directY < 0 && RegExMatch(lineTxt, "i)(?:st[o0]ck[il1]n|get\s*e[l1]v)")) {
                if (fy >= 0.34 && fy <= 0.67)
                    directY := fy
            }
            if (bakeryIndexY < 0 && RegExMatch(lineTxt, "i)baker[yv]\s*[il1]ndex|cookies\s*for\s*rewards"))
                bakeryIndexY := fy
            if (elfCraftingY < 0 && RegExMatch(lineTxt, "i)e[l1]f\s*craft|craft\s*your\s*e[l1]v"))
                elfCraftingY := fy
        }
    }

    candY := -1, src := ""
    if (directY >= 0) {
        candY := directY, src := "ocr-stockings"
    } else if (bakeryIndexY >= 0 && elfCraftingY > bakeryIndexY + 0.10) {
        candY := (bakeryIndexY + elfCraftingY) / 2, src := "ocr-between"
    } else if (bakeryIndexY >= 0 && bakeryIndexY >= 0.34 && bakeryIndexY <= 0.56) {
        candY := bakeryIndexY + 0.088, src := "ocr-below-bakery"
    } else if (elfCraftingY >= 0 && elfCraftingY >= 0.44 && elfCraftingY <= 0.67) {
        candY := elfCraftingY - 0.086, src := "ocr-above-elf"
    }

    if (candY >= 0.35 && candY <= 0.66) {
        greenBtn := FindGreenOpenCenterNearY(candY)
        if greenBtn
            return {x: greenBtn.x, y: greenBtn.y, src: src}
    }

    ; Fallback when scrolled to the bottom: verify red stocking icon at ~0.342, 0.484 + green Open button
    if (CountRedIconPixels(0.325, 0.455, 0.036, 0.055) >= 60) {
        greenBtn := FindGreenOpenCenterNearY(0.480)
        if greenBtn
            return {x: greenBtn.x, y: greenBtn.y, src: "icon-fallback"}
    }
    return 0
}

FindGreenOpenCenterNearY(targetFy) {
    return FindColorCenter(0.575, Max(0.30, targetFy - 0.030), 0.108, 0.060,
        (r, g, b) => (g >= 200 && b <= 95 && r >= 90 && r <= 195), 120)
}

CountRedIconPixels(fx, fy, fw, fh) {
    hwnd := ScriptRunner.FindRobloxWindow(Cfg.window)
    if !hwnd || !EnsureGdip()
        return 0
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
    } catch {
        return 0
    }
    x0 := Round(cx + cw * fx), y0 := Round(cy + ch * fy)
    w := Max(2, Round(cw * fw)), h := Max(2, Round(ch * fh))
    hbm := OCR.CreateHBitmap(x0, y0, w, h, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return 0
    hits := 0
    try {
        y := 0
        while (y < h) {
            x := 0
            while (x < w) {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", y, "uint*", &argb) = 0) {
                    r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                    if (r >= 190 && g <= 80 && b <= 80)
                        hits += 1
                }
                x += 1
            }
            y += 1
        }
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
    return hits
}

; Finds the leftmost white arrow cluster (<-) in the light-blue Stockings sub-header bar.
; Works even if a different stocking name shifts the arrow horizontally.
FindStockingLeftArrow() {
    fallback := {x: Cfg.leftArrowX, y: Cfg.leftArrowY, src: "fallback"}
    hwnd := ScriptRunner.FindRobloxWindow(Cfg.window)
    if !hwnd || !EnsureGdip()
        return fallback
    try {
        if (WinGetMinMax(hwnd) = -1)
            return fallback
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
    } catch {
        return fallback
    }
    fx0 := 0.295, fy0 := 0.312, fw := 0.220, fh := 0.042
    rx := Round(cx + cw * fx0), ry := Round(cy + ch * fy0)
    rw := Max(4, Round(cw * fw)), rh := Max(4, Round(ch * fh))
    hbm := OCR.CreateHBitmap(rx, ry, rw, rh, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return fallback
    try {
        inCluster := false, gap := 0
        sumX := 0, sumY := 0, hits := 0
        x := 0
        while (x < rw) {
            colHits := 0, colSumY := 0
            y := 0
            while (y < rh) {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", y, "uint*", &argb) = 0) {
                    r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                    if (r >= 235 && g >= 235 && b >= 235) {
                        colHits += 1
                        colSumY += y
                    }
                }
                y += 1
            }
            if (colHits > 0) {
                if !inCluster
                    inCluster := true
                gap := 0
                sumX += x * colHits
                sumY += colSumY
                hits += colHits
            } else if inCluster {
                gap += 1
                if (gap >= 4)
                    break
            }
            x += 1
        }
        if (hits >= 18) {
            ax := (rx + sumX / hits - cx) / cw
            ay := (ry + sumY / hits - cy) / ch
            if (ax >= 0.30 && ax <= 0.50 && ay >= 0.30 && ay <= 0.36)
                return {x: Round(ax, 4), y: Round(ay, 4), src: "auto"}
        }
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
    return fallback
}

FindOpenAllButton() {
    hit := FindColorCenter(0.502, 0.618, 0.145, 0.068,
        (r, g, b) => (r >= 215 && g >= 165 && b <= 85), 150)
    if hit
        return {x: hit.x, y: hit.y, src: "auto"}
    return {x: 0.5713, y: 0.6495, src: "fallback"}
}

FindOpen1Button() {
    hit := FindColorCenter(0.356, 0.618, 0.145, 0.068,
        (r, g, b) => (g >= 195 && b <= 95 && r >= 90 && r <= 195), 150)
    if hit
        return {x: hit.x, y: hit.y, src: "auto"}
    return {x: 0.4275, y: 0.6529, src: "fallback"}
}

FindColorCenter(fx, fy, fw, fh, pred, minHits := 80) {
    hwnd := ScriptRunner.FindRobloxWindow(Cfg.window)
    if !hwnd || !EnsureGdip()
        return 0
    try {
        if (WinGetMinMax(hwnd) = -1)
            return 0
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
    } catch {
        return 0
    }
    rx := Round(cx + cw * fx), ry := Round(cy + ch * fy)
    rw := Max(2, Round(cw * fw)), rh := Max(2, Round(ch * fh))
    hbm := OCR.CreateHBitmap(rx, ry, rw, rh, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return 0
    sumX := 0, sumY := 0, hits := 0
    try {
        y := 0
        while (y < rh) {
            x := 0
            while (x < rw) {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", y, "uint*", &argb) = 0) {
                    r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                    if pred(r, g, b) {
                        sumX += x
                        sumY += y
                        hits += 1
                    }
                }
                x += 2
            }
            y += 2
        }
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
    if (hits < minHits)
        return 0
    return {x: Round((rx + sumX / hits - cx) / cw, 4), y: Round((ry + sumY / hits - cy) / ch, 4)}
}

OcrRectPadded(rx, ry, rw, rh, scale := 2.5, pad := 20) {
    res := OcrRectResult(rx, ry, rw, rh, scale, pad)
    return IsObject(res) ? res.obj.Text : ""
}

OcrRectResult(rx, ry, rw, rh, scale := 2.5, pad := 20) {
    if (rw < 4 || rh < 4 || !EnsureGdip())
        return 0
    hbm := OCR.CreateHBitmap(rx, ry, rw, rh, 0, 1)
    pSrc := 0, pDst := 0, pGfx := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pSrc) || !pSrc)
        return 0
    try {
        sW := Ceil(rw * scale), sH := Ceil(rh * scale)
        if (DllCall("gdiplus\GdipCreateBitmapFromScan0", "int", sW + pad * 2, "int", sH + pad * 2, "int", 0, "int", 0x26200A, "ptr", 0, "ptr*", &pDst) || !pDst)
            return 0
        if (DllCall("gdiplus\GdipGetImageGraphicsContext", "ptr", pDst, "ptr*", &pGfx) || !pGfx)
            return 0
        DllCall("gdiplus\GdipSetInterpolationMode", "ptr", pGfx, "int", 7)
        DllCall("gdiplus\GdipGraphicsClear", "ptr", pGfx, "uint", 0xFFFFFFFF)
        DllCall("gdiplus\GdipDrawImageRectRectI", "ptr", pGfx, "ptr", pSrc, "int", pad, "int", pad, "int", sW, "int", sH, "int", 0, "int", 0, "int", rw, "int", rh, "int", 2, "ptr", 0, "ptr", 0, "ptr", 0)
        DllCall("gdiplus\GdipDeleteGraphics", "ptr", pGfx), pGfx := 0
        obj := OCR.FromBitmap(pDst, {scale: 1})
        return {obj: obj, sc: scale, pad: pad}
    } finally {
        if pGfx
            DllCall("gdiplus\GdipDeleteGraphics", "ptr", pGfx)
        if pDst
            DllCall("gdiplus\GdipDisposeImage", "ptr", pDst)
        if pSrc
            DllCall("gdiplus\GdipDisposeImage", "ptr", pSrc)
    }
}

; ------------------------------------------------------- input & helpers --

ForceWindowSize(targetW := 800, targetH := 600) {
    hwnd := ScriptRunner.FindRobloxWindow(Cfg.window)
    if !hwnd
        return
    if (WinGetMinMax(hwnd) != 0) {
        WinRestore hwnd
        Sleep 80
    }
    WinGetClientPos &cx, &cy, &cw, &ch, hwnd
    if (cw = targetW && ch = targetH)
        return
    WinGetPos &wx, &wy, &ww, &wh, hwnd
    if (ww = cw && wh = ch && cw >= A_ScreenWidth - 4 && ch >= A_ScreenHeight - 4) {
        SendEvent "{F11}"
        Sleep 180
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        WinGetPos &wx, &wy, &ww, &wh, hwnd
    }
    bw := Max(0, ww - cw), bh := Max(0, wh - ch)
    newW := targetW + bw, newH := targetH + bh
    nx := Max(0, Min(wx, A_ScreenWidth - newW))
    ny := Max(0, Min(wy, A_ScreenHeight - newH))
    WinMove nx, ny, newW, newH, hwnd
    Sleep 60
}

EnsureRobloxFocus() {
    hwnd := ScriptRunner.FindRobloxWindow(Cfg.window)
    if !hwnd
        throw Error("Roblox window not found.")
    if (WinGetMinMax(hwnd) != 0) {
        WinRestore hwnd
        Sleep 80
    }
    if (WinActive("A") != hwnd) {
        WinActivate hwnd
        WinWaitActive hwnd, , 2
    }
    ForceWindowSize(Cfg.windowW, Cfg.windowH)
}

; Finds the dark scrollbar thumb along the right inner edge of Remote Machines.
; Thumb rows have >= 5 dark pixels across fx=0.690..0.703 (vs <= 2 for the thin outer border).
FindRemoteScrollbarThumb() {
    hwnd := ScriptRunner.FindRobloxWindow(Cfg.window)
    if !hwnd || !EnsureGdip()
        return 0
    try {
        if (WinGetMinMax(hwnd) = -1)
            return 0
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
    } catch {
        return 0
    }
    xStart := Round(cw * 0.690), xEnd := Round(cw * 0.703)
    yStart := Round(ch * 0.340), yEnd := Round(ch * 0.695)
    rx := cx + xStart, ry := cy + yStart
    rw := Max(4, xEnd - xStart + 1), rh := Max(4, yEnd - yStart + 1)
    hbm := OCR.CreateHBitmap(rx, ry, rw, rh, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return 0
    try {
        minRun := Max(10, Round(ch * 0.030))
        minRowDark := Max(4, Round(cw * 0.006))
        bestY0 := -1, bestY1 := -1, bestLen := 0
        curY0 := -1, curY1 := -1, sumX := 0, totalHits := 0
        bestSumX := 0, bestHits := 0
        y := 0
        while (y < rh) {
            rowDark := 0, rowSumX := 0, x := 0
            while (x < rw) {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", y, "uint*", &argb) = 0) {
                    r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                    if (r < 45 && g < 45 && b < 55) {
                        rowDark += 1
                        rowSumX += x
                    }
                }
                x += 1
            }
            if (rowDark >= minRowDark) {
                if (curY0 < 0)
                    curY0 := y, sumX := 0, totalHits := 0
                curY1 := y
                sumX += rowSumX
                totalHits += rowDark
            } else if (curY0 >= 0) {
                len := curY1 - curY0 + 1
                if (len > bestLen)
                    bestLen := len, bestY0 := curY0, bestY1 := curY1, bestSumX := sumX, bestHits := totalHits
                curY0 := -1
            }
            y += 1
        }
        if (curY0 >= 0) {
            len := curY1 - curY0 + 1
            if (len > bestLen)
                bestLen := len, bestY0 := curY0, bestY1 := curY1, bestSumX := sumX, bestHits := totalHits
        }
        if (bestLen < minRun || bestHits <= 0)
            return 0
        fx := (xStart + bestSumX / bestHits) / cw
        fy0 := (yStart + bestY0) / ch
        fy1 := (yStart + bestY1) / ch
        return {x: Round(fx, 4), y: Round((fy0 + fy1) / 2, 4), y0: Round(fy0, 4), y1: Round(fy1, 4)}
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
}

MoveClientFracWithWiggle(fx, fy) {
    hwnd := ScriptRunner.FindRobloxWindow(Cfg.window)
    if !hwnd
        return
    WinGetClientPos &cx, &cy, &cw, &ch, hwnd
    x := Round(cx + cw * fx)
    y := Round(cy + ch * fy)
    MouseMove x, y, 0
    SleepCheck(20)
    MouseMove 2, 2, 0, "R"
    SleepCheck(15)
    MouseMove -2, -2, 0, "R"
    SleepCheck(25)
}

DragClientFrac(fx0, fy0, fx1, fy1, steps := 10) {
    hwnd := ScriptRunner.FindRobloxWindow(Cfg.window)
    if !hwnd
        return
    WinGetClientPos &cx, &cy, &cw, &ch, hwnd
    x0 := Round(cx + cw * fx0), y0 := Round(cy + ch * fy0)
    x1 := Round(cx + cw * fx1), y1 := Round(cy + ch * fy1)
    MoveClientFracWithWiggle(fx0, fy0)
    Click "Down"
    SleepCheck(40)
    Loop steps {
        CheckFlags()
        t := A_Index / steps
        nx := Round(x0 + (x1 - x0) * t)
        ny := Round(y0 + (y1 - y0) * t)
        MouseMove nx, ny, 0
        SleepCheck(18)
    }
    SleepCheck(35)
    Click "Up"
}

ClickClientFrac(fx, fy) {
    hwnd := ScriptRunner.FindRobloxWindow(Cfg.window)
    if !hwnd
        return
    WinGetClientPos &cx, &cy, &cw, &ch, hwnd
    x := Round(cx + cw * fx)
    y := Round(cy + ch * fy)
    MouseMove x, y, 0
    SleepCheck(20)
    MouseMove 2, 2, 0, "R"
    SleepCheck(15)
    MouseMove -2, -2, 0, "R"
    SleepCheck(30)
    Click "Down"
    SleepCheck(55)
    Click "Up"
}

SleepCheck(ms) {
    tEnd := A_TickCount + ms
    while (A_TickCount < tEnd) {
        CheckFlags()
        Sleep 40
    }
}

CheckFlags() {
    if FileExist(StopFlag)
        throw StockingsStop("stop")
    if FileExist(PauseFlag) {
        ScriptRunner.SetScriptBusy("stockings", false, 0)
        oldPhase := Stats.phase
        Stats.phase := "paused"
        WriteState()
        while (FileExist(PauseFlag) && !FileExist(StopFlag))
            Sleep 100
        if FileExist(StopFlag)
            throw StockingsStop("stop")
        ScriptRunner.WaitForGuard(30000, () => FileExist(StopFlag) != "")
        ScriptRunner.SetScriptBusy("stockings", true, 0)
        Stats.phase := oldPhase
        WriteState()
    }
}

; ------------------------------------------------------- config & logging --

LoadStockingsSettings() {
    path := IniPath()
    EnsureDir(APP_ROOT "\lib\config")
    defs := [
        ["window",     "Window",     "ahk_exe RobloxPlayerBeta.exe"],
        ["windowW",    "WindowW",    800],
        ["windowH",    "WindowH",    600],
        ["openAll",    "OpenAll",    1],
        ["autoLoop",   "AutoLoop",   1],
        ["retrySec",   "RetrySec",   60],
        ["trace",      "Trace",      0],
        ["remoteBtnX", "RemoteBtnX", 0.095],
        ["remoteBtnY", "RemoteBtnY", 0.620],
        ["eventTabX",  "EventTabX",  0.270],
        ["eventTabY",  "EventTabY",  0.517],
        ["leftArrowX",     "LeftArrowX",     0.399],
        ["leftArrowY",     "LeftArrowY",     0.332],
        ["maxArrowClicks", "MaxArrowClicks", 6]
    ]
    c := {}
    for d in defs {
        val := IniRead(path, "stockings", d[2], "`n")
        if (val = "`n") {
            val := d[3]
            IniWrite val, path, "stockings", d[2]
        }
        c.%d[1]% := IsNumber(val) ? Number(val) : val
    }
    return c
}

WriteState() {
    EnsureDir(ScriptRunner.IpcDir)
    try {
        IniWrite 1, StatePath, "status", "Running"
        IniWrite ProcessExist(), StatePath, "status", "Pid"
        IniWrite Stats.phase, StatePath, "status", "Phase"
        IniWrite Stats.runs, StatePath, "stats", "Runs"
        IniWrite Stats.opened, StatePath, "stats", "Opened"
        IniWrite Stats.arrowFixes, StatePath, "stats", "ArrowFixes"
        IniWrite Stats.lastStatus, StatePath, "stats", "LastStatus"
    }
}

OnStockingsExit(*) {
    ScriptRunner.ClearScriptState("stockings")
    try {
        IniWrite 0, StatePath, "status", "Running"
        IniWrite "stopped", StatePath, "status", "Phase"
        if FileExist(StopFlag)
            FileDelete StopFlag
        if FileExist(PauseFlag)
            FileDelete PauseFlag
    }
    LogLine("Stockings monitor stopped.")
}

ResolveParent(dir, levels) {
    p := RTrim(dir, "\")
    Loop levels
        SplitPath p, , &p
    return p
}

StockingsFramesDir() => APP_ROOT "\lib\logs\debug_frames\stockings"

CaptureFrame(label) {
    global Frames
    if !Cfg.trace
        return
    try {
        hwnd := ScriptRunner.FindRobloxWindow(Cfg.window)
        if !hwnd
            return
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        if (cw < 40 || ch < 40)
            return
        hbm := OCR.CreateHBitmap(cx, cy, cw, ch, 0, 0.8)
        Frames.Push({label: label, hbm: hbm, ms: Round(A_TickCount - RunT0)})
    }
}

FlushFrames() {
    global Frames, FrameSeq, DirReset
    if !Frames.Length
        return
    dir := StockingsFramesDir()
    if !DirReset {
        EnsureDir(dir)
        try FileDelete dir "\*.png"
        DirReset := true
    }
    for f in Frames {
        FrameSeq += 1
        safe := RegExReplace(f.label, "[^A-Za-z0-9_-]", "_")
        path := Format("{1}\{2:03d}_{3}_{4}ms.png", dir, FrameSeq, safe, f.ms)
        SaveHBitmapPng(f.hbm, path)
    }
    Frames := []
}

IniPath() => APP_ROOT "\lib\config\settings.ini"

EnsureDir(dir) {
    if !DirExist(dir)
        DirCreate dir
}

LogLine(msg) {
    ts := FormatTime(, "HH:mm:ss")
    line := ts "  " msg "`n"
    EnsureDir(APP_ROOT "\lib\logs")
    path := APP_ROOT "\lib\logs\stockings_log.txt"
    Loop 4 {
        try {
            FileAppend line, path
            break
        } catch {
            Sleep 10
        }
    }
}

EnsureGdip() {
    static token := 0
    if !token {
        DllCall("LoadLibrary", "str", "gdiplus", "ptr")
        si := Buffer(24, 0)
        NumPut("uint", 1, si, 0)
        if DllCall("gdiplus\GdiplusStartup", "ptr*", &token, "ptr", si, "ptr", 0)
            token := 0
    }
    return token != 0
}

SaveHBitmapPng(hbm, path) {
    static clsid := 0
    if !EnsureGdip()
        return false
    if !clsid {
        clsid := Buffer(16, 0)
        DllCall("ole32\CLSIDFromString", "wstr", "{557CF406-1A04-11D3-9A73-0000F81EF32E}", "ptr", clsid)
    }
    pBitmap := 0
    if DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBitmap) || !pBitmap
        return false
    try {
        return DllCall("gdiplus\GdipSaveImageToFile", "ptr", pBitmap, "wstr", path, "ptr", clsid, "ptr", 0) = 0
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBitmap)
    }
}
