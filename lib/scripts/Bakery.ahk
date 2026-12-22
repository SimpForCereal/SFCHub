#Requires AutoHotkey v2.0
#SingleInstance Force
; ============================================================================
;  Bakery.ahk - standalone Christmas Bakery macro for Rebirth Champions: Ultimate.
;  Runs as its own AutoHotkey v2 process via ScriptRunner alongside other macros
;  and cooperates with SessionGuard busy locks.
;
;  Flow (from gameplay recordings):
;    1) Teleport to Christmas Bakery (coin icon above Christmas Event Teleport)
;    2) Walk forward & left to Station 1 (Dough Station) -> press E
;    3) Move right to Station 2 (Cookie Cutter) -> press E, wait cutting done, press E
;    4) Move right to Station 3 (Oven) -> press E, wait until "Perfect!" -> press E
;    5) Move right to Station 4 (Decoration Station) -> press E, wait done, press E
;    6) Read "Current Cookie" Total Value:
;       - If WaitForDev = 1 and value > MinDevValue:
;           Wait ONLY for "A Dev Customer has entered your Bakery!" (ignoring
;           normal VIPs), disable Helper 5, sell at Counter, re-enable Helper 5.
;       - Else if WaitForVip = 1 and value > MinVipValue:
;           Wait for a VIP or Dev Customer, disable Helper 5 (Sell Shelf)
;           at the Bakery Helpers bench, sell held cookie at the Counter,
;           re-enable Helper 5, and loop.
;       - Else:
;           Move right to Sell Shelf -> press E, reset (teleport or walk left),
;           and loop.
; ============================================================================

CoordMode "Mouse", "Screen"
SendMode "Event"
SetKeyDelay -1, -1
SetMouseDelay 10
DllCall("SetThreadDpiAwarenessContext", "ptr", -4, "ptr")
DllCall("Winmm\timeBeginPeriod", "UInt", 1)

global APP_ROOT := FileExist(A_ScriptDir "\App.ahk") ? A_ScriptDir : ResolveParent(A_ScriptDir, 2)

#Include %A_ScriptDir%\..\core\ScriptRunner.ahk
#Include %A_ScriptDir%\..\ocr\OCR.ahk
#Include %A_ScriptDir%\..\account\SecureAccount.ahk
#Include %A_ScriptDir%\..\webhook\Webhook.ahk

global Cfg := LoadBakerySettings()
global StatePath := ScriptRunner.BakeryStatePath
global StopFlag := ScriptRunner.BakeryStopFlag
global PauseFlag := ScriptRunner.BakeryPauseFlag
global Held := Map()
global Stats := {phase: "starting", loops: 0, cookiesMade: 0, cookiesSold: 0, vipSold: 0, devSold: 0, lastValue: 0, bestValue: 0, vipsSkipped: 0, retries: 0, ocrFixes: 0, shelfNudgeMs: 0}
global AlignGain := {x: 0.0016, y: 0.0011}
global LastCookieCardText := ""
global Zoomed := false
global AxeEquipped := false
global Frames := []
global FrameSeq := 0
global DirReset := false
global RunT0 := A_TickCount

class BakeryStop extends Error {
}

EnsureDir(ScriptRunner.IpcDir)
OnExit(OnBakeryExit)
WriteState()
LogLine(Format("Bakery macro started (PID {}, MinVip={}, MinDev={}, WaitVip={}, WaitDev={}, WalkSpeed={:.1f}, WalkScale={:.3f}x, EquipAxe={}, AxeKey={}, Trace={}).", ProcessExist(), Cfg.minVipValue, Cfg.minDevValue, Cfg.waitForVip, Cfg.waitForDev, Cfg.walkSpeed, Cfg.walkScale, Cfg.equipAxe, Cfg.axeKey, Cfg.trace))
try Webhook.Event("BakeryStart", "Bakery started", Format("VIP >= {} ({}) | Dev >= {} ({}) | SellUnreadable={}`nWalk {:.1f} ({:.3f}x) | AutoDisableSeller={}", FormatValue(Cfg.minVipValue), Cfg.waitForVip ? "ON" : "OFF", FormatValue(Cfg.minDevValue), Cfg.waitForDev ? "ON" : "OFF", Cfg.sellUnreadable, Cfg.walkSpeed, Cfg.walkScale, Cfg.autoDisableSeller), 0x5865F2, false, 0)

try {
    RunBakeryLoop()
} catch BakeryStop {
    LogLine("Bakery macro stopped by request.")
} catch Error as e {
    Stats.phase := "error"
    WriteState()
    LogLine("ERROR: Bakery stopped: " e.Message)
    try Webhook.Event("Error", "Bakery macro stopped", e.Message, 0xED4245, true, 0, true)
    try Webhook.Flush(2500)
} finally {
    FlushFrames()
    ReleaseAllKeys()
    ScriptRunner.ClearScriptState("bakery")
    try Webhook.Event("BakeryStop", "Bakery session recap", Format("Runtime: {} | Made: {} | Sold: {} (VIP: {}, Dev: {})`nBest cookie: {} | Retries: {} | VIPs skipped: {}{}", FormatDurSec((A_TickCount - RunT0) // 1000), Stats.cookiesMade, Stats.cookiesSold, Stats.vipSold, Stats.devSold, Stats.bestValue > 0 ? FormatValue(Stats.bestValue) : "—", Stats.retries, Stats.vipsSkipped, Webhook.On("BakeryOcrNote") ? " | OCR fixes: " Stats.ocrFixes : ""), 0x71717A, false, 0)
    try Webhook.Flush(2500)
}
ExitApp()

; -------------------------------------------------------------- main loop --

RunBakeryLoop() {
    global Cfg, Stats
    firstCycle := true
    loopsSinceReset := 0
    consecUnreadable := 0
    Loop {
        CheckFlags()
        Cfg := LoadBakerySettings()

        ScriptRunner.WaitForGuard(30000, () => FileExist(StopFlag) != "")
        ScriptRunner.SetScriptBusy("bakery", true, 0)
        EnsureRobloxFocus()

        needReset := (firstCycle || Cfg.resetByTeleport || (Cfg.resetEveryLoops > 0 && loopsSinceReset >= Cfg.resetEveryLoops))
        if (!firstCycle && !Cfg.resetByTeleport && Cfg.resetEveryLoops > 0 && loopsSinceReset >= Cfg.resetEveryLoops)
            LogLine("Periodic resync (" loopsSinceReset " walk-back loops) — teleporting to clear drift.")
        if needReset {
            Stats.phase := "teleporting"
            WriteState()
            TeleportToBakery()
            SetupCamera()
            if (Cfg.equipAxe && !AxeEquipped)
                EquipAxe()
            SleepCheck(600)
            WalkToDoughStation()
            loopsSinceReset := 0
        } else {
            Stats.phase := "walking"
            WriteState()
            WalkLeftToDoughStation()
        }
        firstCycle := false

        ; 1. Dough Station (E with verified retry; NEVER throw a high-value or unreadable leftover cookie onto Sell Shelf)
        Stats.phase := "dough"
        WriteState()
        AlignStation("Dough")
        CaptureFrame("st1_dough_before")
        gotDough := false
        if IsCurrentCookieVisible() {
            res := HandleLeftoverCookieAtDough()
            if !res
                return
            if (res != 2) {
                firstCycle := true
                FlushFrames()
                continue
            }
            gotDough := true
        }
        if !gotDough {
            LogLine("Station 1: Grabbing dough...")
            Loop 3 {
                CheckFlags()
                if (A_Index > 1) {
                    Stats.retries += 1
                    LogLine("Dough: input did not register — retrying E (" (A_Index - 1) "/2)...")
                    try Webhook.Event("BakeryRetry", "Bakery: Dough E retry", "Dough input missed — retried E (" (A_Index - 1) "/2).", 0xFAA61A, false, 45)
                    SleepCheck(180)
                }
                TapKey(Cfg.interactKey)
                SleepCheck(Max(600, Cfg.afterDoughMs))
                CaptureFrame("st1_dough_after" (A_Index > 1 ? "_r" A_Index : ""))
                if (VerifyStationToast("dough", "i)\bd[o0][uv]gh", A_Index = 3 ? 3 : 1, A_Index = 3) || IsCurrentCookieVisible()) {
                    gotDough := true
                    break
                }
            }
        }
        if !gotDough {
            if IsCurrentCookieVisible() {
                res := HandleLeftoverCookieAtDough()
                if !res
                    return
                if (res = 2)
                    gotDough := true
            }
            if !gotDough {
                firstCycle := true
                FlushFrames()
                continue
            }
        }

        ; 2. Cookie Cutter (move right, nudge forward, E with state-checked retry, wait, verified take E)
        Stats.phase := "cutter"
        WriteState()
        HoldWalkMs(Cfg.rightKey, Cfg.cutterStepMs)
        HoldWalkMs(Cfg.forwardKey, Cfg.cutterForwardMs)
        SleepCheck(300)
        AlignStation("Cutter")
        CaptureFrame("st2_cutter_before")
        LogLine("Station 2: Using Cookie Cutter...")
        TapKey(Cfg.interactKey)
        cutterReady := WaitCuttingDoneWithRetry()
        CaptureFrame("st2_cutter_after")
        if (!cutterReady && !VerifyStationToast("cutter", "i)\bc[uv][tl1!i]")) {
            firstCycle := true
            FlushFrames()
            continue
        }
        Loop 3 {
            CheckFlags()
            TapKey(Cfg.interactKey)
            SleepCheck(350)
            if (CutterPromptState() != "take")
                break
            if (A_Index < 3) {
                Stats.retries += 1
                LogLine("Cutter: 'Take Cookie' prompt still showing — retrying E (" A_Index "/2)...")
                try Webhook.Event("BakeryRetry", "Bakery: Cutter Take retry", "'Take Cookie' prompt stayed open — retried E (" A_Index "/2).", 0xFAA61A, false, 45)
            }
        }
        SleepCheck(250)
        didPreOvenReset := false
        rareHint := ReadCookieDoughHint()
        if (rareHint != "") {
            didPreOvenReset := true
            ResetToOvenForRareCookie(rareHint, &loopsSinceReset)
        }

        ; 3. Oven (step back to clear hearth edge, move right, E with green-bar retry, wait until "Perfect!", verified pull E)
        Stats.phase := "oven"
        WriteState()
        if !didPreOvenReset {
            HoldWalkMs(Cfg.backKey, Cfg.ovenBackMs)
            HoldWalkMs(Cfg.rightKey, Cfg.ovenStepMs)
            HoldWalkMs(Cfg.forwardKey, Cfg.ovenForwardMs)
            SleepCheck(300)
            rareHint := ReadCookieDoughHint()
            if (rareHint != "") {
                didPreOvenReset := true
                ResetToOvenForRareCookie(rareHint, &loopsSinceReset)
            }
        }
        AlignStation("Oven")
        CaptureFrame("st3_oven_before")
        LogLine("Station 3: Baking cookie — waiting for Perfect!...")
        TapKey(Cfg.interactKey)
        ovenRes := WaitOvenPerfect(Cfg.ovenTimeoutMs)
        gotPerfect := ovenRes.ok
        CaptureFrame(gotPerfect ? "st3_oven_perfect" : "st3_oven_timeout")
        TapKey(Cfg.interactKey)
        if gotPerfect {
            SleepCheck(260)
            Loop 2 {
                CheckFlags()
                if !FindOvenGreenZone(true)
                    break
                Stats.retries += 1
                LogLine("Oven: baking bar still visible after pull — retrying E (" A_Index "/2)...")
                try Webhook.Event("BakeryRetry", "Bakery: Oven pull retry", "Baking bar stayed visible after pull — retried E (" A_Index "/2).", 0xFAA61A, false, 45)
                TapKey(Cfg.interactKey)
                SleepCheck(260)
            }
        } else {
            SleepCheck(Max(650, Cfg.afterOvenMs))
        }
        LogLine(gotPerfect ? "Oven: Pulled out on Perfect!" : "Oven: Timeout reached — pulled cookie out.")
        if gotPerfect
            SleepCheck(Max(390, Cfg.afterOvenMs - 260))
        CaptureFrame("st3_oven_after")
        if !gotPerfect {
            LogLine("FAILSAFE: Oven missed Perfect! — teleport-resetting next cycle.")
            ; Continue through Decor/Shelf so the burnt cookie is cleared instead of stuck in hand.
        } else if !VerifyStationToast("oven", "i)(?:p[e3]rf[e3]c|bak[e3]d|b[uv]rnt)") {
            LogLine("WARNING: Oven toast OCR missed despite Perfect! hit — continuing so cookie is not stranded.")
        }

        ; 4. Decoration Station (step back to clear oven hearth, move right, nudge forward, E, wait, E to take cookie)
        decorDrift := false
        Stats.phase := "decorate"
        WriteState()
        ; Closed-loop X trim using the Oven green bar position (centered ~0.505).
        decorStep := Cfg.decorStepMs
        if (gotPerfect && ovenRes.zoneMid >= 0 && Abs(0.505 - ovenRes.zoneMid) >= 0.035) {
            xTrim := Max(-90, Min(130, Round((0.505 - ovenRes.zoneMid) * 500)))
            decorStep := Max(120, Cfg.decorStepMs - xTrim)
            if Cfg.trace
                LogLine(Format("TRACE Oven-trim: fx={:.3f} -> Decor right {}ms ({:+d}ms)", ovenRes.zoneMid, decorStep, -xTrim))
        }
        HoldWalkMs(Cfg.backKey, Cfg.decorBackMs)
        HoldWalkMs(Cfg.rightKey, decorStep)
        HoldWalkMs(Cfg.forwardKey, Cfg.decorForwardMs)
        SleepCheck(300)
        AlignStation("Decor")
        CaptureFrame("st4_decor_before")
        LogLine("Station 4: Decorating cookie...")
        TapKey(Cfg.interactKey)
        decorOk := WaitDecoratingDone()
        CaptureFrame("st4_decor_after")
        TapKey(Cfg.interactKey)
        SleepCheck(400)
        CaptureFrame("st4_decor_taken")
        if !decorOk
            decorDrift := true
        if !VerifyStationToast("decor", "i)(?:ready\s*to\s*se[l1]{2}|to\s*se[l1]{2}|your\s*cook)") {
            firstCycle := true
            FlushFrames()
            continue
        }

        Stats.cookiesMade += 1
        Stats.loops += 1

        ; 5. Read Current Cookie Total Value (retry once if unreadable so we never blindly dump a high-value cookie)
        val := ReadCookieValue()
        if (val < 0) {
            SleepCheck(350)
            val := ReadCookieValue()
        }
        Stats.lastValue := val
        if (val > 0 && val > Stats.bestValue) {
            prevBest := Stats.bestValue
            Stats.bestValue := val
            minBestAlert := Max(1, Cfg.minVipValue)
            if (val >= minBestAlert) {
                tierCol := (Cfg.waitForDev && val >= Cfg.minDevValue) ? 0x9B59B6 : 0xF1C40F
                try Webhook.Event("BakeryRecord", "Bakery: New best cookie!", Format("Value: {} (prev best: {})`nMade: {} | Sold: {} | VIP: {} | Dev: {}", FormatValue(val), prevBest > 0 ? FormatValue(prevBest) : "none", Stats.cookiesMade, Stats.cookiesSold, Stats.vipSold, Stats.devSold), tierCol, true, 15)
            }
        }
        LogLine("Cookie ready! Total Value: " (val >= 0 ? FormatValue(val) : "unreadable") " (VIP: " FormatValue(Cfg.minVipValue) ", Dev: " FormatValue(Cfg.minDevValue) ")")
        FlushFrames()

        forceReset := false
        if !gotPerfect {
            LogLine("FAILSAFE: Oven missed Perfect! — teleport-resetting next cycle.")
            try Webhook.Event("BakeryRetry", "Bakery: Oven missed Perfect!", "Timed out waiting for Perfect! bar — resetting after clearing cookie.", 0xFAA61A, false, 45)
            forceReset := true
        } else if (ovenRes.zoneMid >= 0 && (ovenRes.zoneMid < 0.30 || ovenRes.zoneMid > 0.70)) {
            LogLine(Format("FAILSAFE: Oven drifted off center (fx={:.3f}) — teleport-resetting next cycle.", ovenRes.zoneMid))
            try Webhook.Event("BakeryRetry", "Bakery: Oven drift resync", Format("Green bar drifted off center (fx={:.3f}) — teleport-resetting next loop.", ovenRes.zoneMid), 0xFAA61A, false, 45)
            forceReset := true
        } else if (ovenRes.zoneY0 >= 0.232) {
            LogLine(Format("FAILSAFE: Oven bar shifted low (y0={:.3f}, cols={}) — teleport-resetting next cycle.", ovenRes.zoneY0, ovenRes.zoneCols))
            try Webhook.Event("BakeryRetry", "Bakery: Oven drift resync", Format("Oven bar shifted low (y0={:.3f}, cols={}) — teleport-resetting next loop.", ovenRes.zoneY0, ovenRes.zoneCols), 0xFAA61A, false, 45)
            forceReset := true
        } else if decorDrift {
            LogLine("FAILSAFE: Decor wait hit ceiling — teleport-resetting next cycle.")
            forceReset := true
        }
        if (val < 0) {
            consecUnreadable += 1
            if (consecUnreadable >= 2) {
                LogLine("FAILSAFE: " consecUnreadable " unreadable cookies in a row — teleport-resetting next cycle.")
                forceReset := true
                consecUnreadable := 0
            }
        } else {
            consecUnreadable := 0
        }

        if (Cfg.waitForDev && val >= 0 && val >= Cfg.minDevValue) {
            HandleHighValueCookie(val, true)
            firstCycle := true
        } else if (Cfg.waitForVip && val >= 0 && val >= Cfg.minVipValue) {
            HandleHighValueCookie(val, false)
            ; Always teleport cleanly back to the Bakery after a VIP/Dev sale
            firstCycle := true
        } else if (val < 0 && !gotPerfect && !IsHighValueCardHint(LastCookieCardText)) {
            LogLine("Burnt fallback: oven missed Perfect and cookie is unreadable (no rare dough/shape hint) — placing on Sell Shelf.")
            try Webhook.Event("BakeryBurnt", "Bakery: Burnt cookie cleared", "Oven missed Perfect and card was unreadable (no rare dough/shape) — placed on Sell Shelf.", 0x95A5A6, false, 30)
            deposited := DepositToSellShelf()
            if !deposited {
                LogLine("FAILSAFE: Cookie still held after Sell Shelf — teleport-resetting next cycle.")
                forceReset := true
            }
            firstCycle := true
        } else if (val < 0 && !Cfg.sellUnreadable && (Cfg.waitForVip || Cfg.waitForDev)) {
            LogLine("SAFETY: Cookie value unreadable after retry — holding for VIP/Dev instead of Sell Shelf (SellUnreadable=0).")
            try Webhook.Event("BakerySafety", "Bakery: Unreadable cookie safety hold", "Could not read cookie value after retry — holding for VIP/Dev instead of throwing on Sell Shelf.", 0xFAA61A, true, 15)
            HandleHighValueCookie(-1, false)
            firstCycle := true
        } else {
            deposited := DepositToSellShelf()
            if !deposited {
                LogLine("FAILSAFE: Cookie still held after Sell Shelf — teleport-resetting next cycle.")
                forceReset := true
            }
            if forceReset
                firstCycle := true
            else
                loopsSinceReset += 1
            SleepCheck(1800) ; unhurried pacing between cycles
        }
        FlushFrames()
        WriteState()
    }
}

DepositToSellShelf() {
    global Stats
    Stats.shelfNudgeMs := 0
    Stats.phase := "shelf"
    WriteState()
    HoldWalkMs(Cfg.rightKey, Cfg.shelfStepMs)
    HoldWalkMs(Cfg.forwardKey, Cfg.shelfForwardMs)
    SleepCheck(300)
    CaptureFrame("shelf_before")
    LogLine("Placing cookie on Sell Shelf...")
    TapKey(Cfg.interactKey)
    SleepCheck(Max(650, Cfg.afterShelfMs))
    Loop 2 {
        if !IsCurrentCookieVisible()
            break
        LogLine("Sell Shelf: cookie still held — retrying E (" A_Index "/2)...")
        SleepCheck(300)
        TapKey(Cfg.interactKey)
        SleepCheck(400)
    }
    if IsCurrentCookieVisible()
        return false
    Stats.cookiesSold += 1
    return true
}

HandleHighValueCookie(val, devOnly := false, fromLeftover := false) {
    global Stats
    valLabel := val >= 0 ? FormatValue(val) : "unreadable (safety hold)"
    Stats.phase := "walking_helpers"
    WriteState()
    if devOnly {
        LogLine("DEV-TIER cookie (" valLabel " >= " FormatValue(Cfg.minDevValue) ")! Opening Helpers GUI, then pre-walking to Counter to wait for a Dev Customer...")
        try Webhook.Event("BakeryDevReady", "Bakery: Dev-tier cookie ready", "Holding cookie worth " valLabel " (>= " FormatValue(Cfg.minDevValue) ") at Counter for a Dev Customer only — ignoring VIPs.", 0x9B59B6, true, 0)
    } else {
        LogLine("High-value cookie (" valLabel (val >= 0 ? " >= " FormatValue(Cfg.minVipValue) : "") ")! Opening Helpers GUI, then pre-walking to Counter...")
        try Webhook.Event("BakeryVipReady", "Bakery: High-value cookie ready", "Holding cookie worth " valLabel " at Counter for a VIP or Dev Customer.", 0xFAA61A, true, 0)
    }

    ; 1) Walk South past the Sell Shelf chest, then East onto the Helpers platform so the GUI opens.
    ;    Leftover path from Dough stops at Z0 (~145ms behind normal Decor's Z), so subtract that offset.
    decorZOffset := fromLeftover ? Max(0, Cfg.cutterForwardMs - Cfg.ovenBackMs + Cfg.ovenForwardMs - Cfg.decorBackMs + Cfg.decorForwardMs) : 0
    helpersBack := Max(100, Cfg.toHelpersBackMs - decorZOffset)
    HoldWalkMs(Cfg.backKey, helpersBack)
    HoldWalkMs(Cfg.rightKey, Cfg.toHelpersRightMs)
    SleepCheck(250)
    CaptureFrame("helpers_before_e")
    guiReady := OpenHelpersPopup(true)
    CaptureFrame("helpers_open")

    ; 2) Move off the Helper platform and pre-walk to the Sell Counter while the Helpers GUI stays open
    HoldWalkMs(Cfg.leftKey, Cfg.benchToCounterLeftMs)
    HoldWalkMs(Cfg.forwardKey, Cfg.benchToCounterMs)
    HoldWalkMs(Cfg.rightKey, Cfg.benchToCounterRightMs)
    SleepCheck(250)
    CaptureFrame("counter_waiting")
    FlushFrames()
    if !guiReady
        LogLine("WARNING: Helpers GUI did not open at bench before pre-walking to Counter.")

    Stats.phase := devOnly ? "waiting_dev" : "waiting_vip"
    WriteState()
    bakeryHwnd := WinExist(Cfg.window)
    ; Temporarily release busy lock while passively watching for the target customer toast
    ; so SessionGuard can keep all sessions alive during long waits.
    ; PrintWindow keeps scanning bakeryHwnd even while covered by other Roblox windows.
    ; Do NOT disable Helper 5 yet — only disable once the customer enters.
    ScriptRunner.SetScriptBusy("bakery", false, 0)
    waitT0 := A_TickCount
    skippedThisWait := 0
    roleToast := ""
    waitMaxMs := devOnly ? (Cfg.devWaitMaxSec > 0 ? Cfg.devWaitMaxSec * 1000 : 0) : Cfg.vipWaitMaxSec * 1000
    role := WaitForCustomer(waitMaxMs, devOnly, valLabel, &skippedThisWait, waitT0, &roleToast, &bakeryHwnd)

    ; Optional fallback: if a Dev wait times out and DevTimeoutFallbackVip=1 (with WaitForVip=1),
    ; fall back to waiting for a VIP/Dev instead of discarding an expensive cookie on reset.
    if (role = "" && devOnly && Cfg.devTimeoutFallbackVip && Cfg.waitForVip) {
        LogLine("Dev wait timed out after " Cfg.devWaitMaxSec "s — falling back to waiting for VIP/Dev so cookie is not wasted.")
        try Webhook.Event("BakeryTimeout", "Bakery: Dev wait timed out (fallback to VIP)", "Held " valLabel " for " FormatDurSec(Cfg.devWaitMaxSec) " (" skippedThisWait " VIPs skipped). Falling back to VIP/Dev.", 0xFAA61A, true, 15)
        Stats.phase := "waiting_vip"
        WriteState()
        role := WaitForCustomer(Cfg.vipWaitMaxSec * 1000, false, valLabel, &skippedThisWait, waitT0, &roleToast, &bakeryHwnd)
    }

    waitedSec := (A_TickCount - waitT0) // 1000
    ; Claim busy BEFORE WaitForGuard() so an active sweep pauses immediately for the sale.
    ScriptRunner.SetScriptBusy("bakery", true, 0)
    ScriptRunner.WaitForGuard(30000, () => FileExist(StopFlag) != "")
    EnsureRobloxFocus(bakeryHwnd)

    if (role = "") {
        waitLabel := devOnly ? ("Dev (" Cfg.devWaitMaxSec "s)") : ("VIP/Dev (" Cfg.vipWaitMaxSec "s)")
        LogLine("WARNING: " waitLabel " wait timed out — closing GUI and teleporting back to reset.")
        try Webhook.Event("BakeryTimeout", "Bakery: " waitLabel " wait timed out", "Closing Helpers GUI and resetting after waiting " FormatDurSec(waitedSec) " for " valLabel ".", 0xED4245, true, 15)
        if IsHelpersPopupOpen()
            CloseHelpersPopup()
        return
    }

    roleName := (role = "dev") ? "Dev Customer" : "VIP Customer"
    LogLine(roleName " approached! [toast: " (roleToast != "" ? SubStr(roleToast, 1, 100) : "?") "] Disabling Helper 5 and selling at Counter...")
    CaptureFrame(role "_detected")
    try Webhook.Event("BakeryApproach", "Bakery: " roleName " approached", "Attempting to sell cookie worth " valLabel " after waiting " FormatDurSec(waitedSec) (skippedThisWait > 0 ? " (" skippedThisWait " VIP(s) skipped)" : "") ".", (role = "dev") ? 0x9B59B6 : 0x3BA55D, true, 0)

    Stats.phase := "selling_vip"
    WriteState()

    sellerDisabled := false
    if Cfg.autoDisableSeller {
        sellerDisabled := SetHelper5State(false, false) ; leave Helpers GUI open for instant re-enable after sale
        if !sellerDisabled {
            LogLine("WARNING: Could not confirm Helper 5 (Sell Shelf) was disabled — selling anyway.")
            try Webhook.Event("BakerySaleFail", "Bakery: Helper 5 disable unconfirmed", "Selling " valLabel " to " roleName " anyway.", 0xFAA61A, true, 15)
        }
    } else {
        LogLine("AutoDisableSeller is OFF — make sure Helper 5 is disabled.")
    }
    CaptureFrame("counter_before_sell")

    sold := false
    payout := ""
    Loop 5 {
        CheckFlags()
        TapKey(Cfg.interactKey)
        SleepCheck(900)
        if CheckCookieSold(&payout) {
            sold := true
            break
        }
    }
    CaptureFrame("counter_after_sell")
    if sold {
        if (role = "dev")
            Stats.devSold += 1
        else
            Stats.vipSold += 1
        Stats.cookiesSold += 1
        LogLine("Sold held cookie (" valLabel ") to " roleName "!" (payout != "" ? " Payout: " payout : ""))
        skipNote := skippedThisWait > 0 ? "`nVIPs skipped while waiting: " skippedThisWait : ""
        payNote := payout != "" ? "`nPayout: " payout : ""
        bonusNote := (!devOnly && role = "dev") ? "`nBonus: Dev showed up during a VIP wait!" : ""
        try Webhook.Event("BakerySale", "Bakery: Sold to " roleName "!", Format("Cookie: {} | Waited: {}{}{}{}`nSession: {} made, {} sold (VIP: {}, Dev: {})", valLabel, FormatDurSec(waitedSec), payNote, skipNote, bonusNote, Stats.cookiesMade, Stats.cookiesSold, Stats.vipSold, Stats.devSold), (role = "dev") ? 0x9B59B6 : 0x3BA55D, true, 0)
    } else {
        LogLine("WARNING: Could not confirm " roleName " sale at Counter.")
        try Webhook.Event("BakerySaleFail", "Bakery: Sale unconfirmed", "Could not confirm selling " valLabel " to " roleName " at the Counter.", 0xED4245, true, 15)
    }

    if (Cfg.autoDisableSeller && sellerDisabled) {
        if SetHelper5State(true, true)
            LogLine("Re-enabled Helper 5 (Sell Shelf) — teleporting back.")
        else {
            LogLine("WARNING: Could not confirm Helper 5 was re-enabled.")
            try Webhook.Event("BakerySaleFail", "Bakery: Helper 5 re-enable unconfirmed", "Check Helper 5 (Sell Shelf) in Roblox.", 0xFAA61A, true, 15)
        }
    } else if IsHelpersPopupOpen() {
        CloseHelpersPopup()
    }
}

; ---------------------------------------------------- teleport & movement --

TeleportToBakery() {
    Loop 4 {
        CheckFlags()
        EnsureRobloxFocus()
        open := IsTeleportMenuOpen()
        if !open {
            TapKey(Cfg.tpKey)
            SleepCheck(450)
            open := IsTeleportMenuOpen()
        }
        if !open {
            LogLine("Teleport menu did not open — retrying (" A_Index "/4)...")
            CaptureFrame("tp_blocked_" A_Index)
            FlushFrames()
            SleepCheck(300)
            continue
        }
        CaptureFrame("tp_menu_open_" A_Index)
        pos := 0
        if (Cfg.coinBtnSaved && A_Index = 1)
            pos := {x: Cfg.coinBtnX, y: Cfg.coinBtnY, src: "saved"}
        if !pos
            pos := FindBakeryCoinButton()
        if !pos
            pos := {x: Cfg.coinBtnX, y: Cfg.coinBtnY, src: "fallback"}
        LogLine(Format("Clicking Bakery coin ({}) at ({:.4f}, {:.4f})...", pos.src, pos.x, pos.y))
        ClickClientFrac(pos.x, pos.y)
        SleepCheck(Cfg.tpLoadMs)
        if !IsTeleportMenuOpen() {
            LogLine("Teleported to Christmas Bakery.")
            CaptureFrame("tp_after_load")
            FlushFrames()
            return
        }
        LogLine("Teleport menu still open — retrying (" A_Index "/4)...")
        CaptureFrame("tp_miss_" A_Index)
        FlushFrames()
        TapKey(Cfg.tpKey)
        SleepCheck(300)
    }
    throw Error("Could not confirm teleport to Christmas Bakery after 4 tries.")
}

; Same scroll-out reset as PresentDelivery.ahk (30x WheelUp to reset, then ZoomNotches WheelDown)
SetupCamera() {
    global Zoomed
    hwnd := WinExist(Cfg.window)
    if !hwnd
        return
    WinGetClientPos &cx, &cy, &cw, &ch, hwnd
    MouseMove Round(cx + cw * 0.5), Round(cy + ch * 0.5), 0
    SleepCheck(20)
    if !Zoomed {
        Loop 30 {
            CheckFlags()
            Send "{WheelUp}"
            SleepCheck(8)
        }
        SleepCheck(70)
        Loop Cfg.zoomNotches {
            CheckFlags()
            Send "{WheelDown}"
            SleepCheck(25)
        }
        Zoomed := true
    }
    SleepCheck(40)
    CaptureFrame("after_camera")
    FlushFrames()
}

; ----------------------------------------------------------------------------
; Closed-loop station alignment (ProximityPrompt box tracking).
; ----------------------------------------------------------------------------
AlignStation(name, search := false) {
    global AlignGain
    if !Cfg.alignEnabled
        return -1
    tx := Cfg.%"align" name "X"%, ty := Cfg.%"align" name "Y"%
    p := LocatePrompt(name, tx, ty, 0.28, 0.13)
    if !p
        p := LocatePrompt(name, tx, ty, 0.55, 0.34, true)
    if (!p && search)
        p := AlignSearch(name, tx, ty)
    if !p {
        if Cfg.trace
            LogLine(Format("TRACE Align {}: prompt not visible{}", name, search ? " (search failed)" : ""))
        return 0
    }
    first := p
    nudges := 0
    verified := false
    Loop 5 {
        CheckFlags()
        ex := p.cx - tx, ey := p.cy - ty
        nx := Abs(ex) / 0.030, ny := Abs(ey) / 0.025
        if (nx <= 1 && ny <= 1)
            break
        if (!verified) {
            if !PromptTextMatches(name, p) {
                if Cfg.trace
                    LogLine(Format("TRACE Align {}: ignored non-matching dark box ({:.3f},{:.3f} f={:.2f})", name, p.cx, p.cy, p.fill))
                return 0
            }
            verified := true
        }
        axis := (ny > 1) ? "y" : "x"
        if (axis = "y") {
            ms := Min(260, Max(25, Round(Abs(ey) / AlignGain.y * 0.85)))
            key := (ey > 0) ? Cfg.backKey : Cfg.forwardKey
            signed := (ey > 0) ? -ms : ms
        } else {
            ms := Min(260, Max(25, Round(Abs(ex) / AlignGain.x * 0.85)))
            key := (ex > 0) ? Cfg.rightKey : Cfg.leftKey
            signed := (ex > 0) ? ms : -ms
        }
        HoldWalkMs(key, ms)
        nudges += 1
        SleepCheck(180)
        q := LocatePrompt(name, tx, ty, 0.28, 0.13)
        if !q
            q := LocatePrompt(name, tx, ty, 0.55, 0.34, true)
        if !q {
            if Cfg.trace
                LogLine(Format("TRACE Align {}: lost prompt after {} {}ms", name, axis, signed))
            return 1
        }
        if (ms >= 30) {
            if (axis = "y")
                gObs := (q.cy - p.cy) / signed
            else
                gObs := -(q.cx - p.cx) / signed
            if (gObs >= 0.0005 && gObs <= 0.0050) {
                if (axis = "y")
                    AlignGain.y := 0.5 * AlignGain.y + 0.5 * gObs
                else
                    AlignGain.x := 0.5 * AlignGain.x + 0.5 * gObs
            }
        }
        p := q
    }
    if (Cfg.trace && (nudges > 0 || Abs(first.cx - tx) > 0.03 || Abs(first.cy - ty) > 0.025))
        LogLine(Format("TRACE Align {}: ({:.3f},{:.3f}) -> ({:.3f},{:.3f}) target ({:.3f},{:.3f}) nudges={} gain=({:.4f},{:.4f})", name, first.cx, first.cy, p.cx, p.cy, tx, ty, nudges, AlignGain.x, AlignGain.y))
    return 1
}

AlignSearch(name, tx, ty) {
    offsets := [[0, 90], [0, 170], [110, 90], [-110, 90], [0, -90], [110, 0], [-110, 0]]
    curX := 0, curZ := 0
    if Cfg.trace
        LogLine("TRACE Align " name ": no prompt - probing nearby spots...")
    for off in offsets {
        CheckFlags()
        dx := off[1] - curX, dz := off[2] - curZ
        if (dz != 0)
            HoldWalkMs(dz > 0 ? Cfg.forwardKey : Cfg.backKey, Abs(dz))
        if (dx != 0)
            HoldWalkMs(dx > 0 ? Cfg.rightKey : Cfg.leftKey, Abs(dx))
        curX := off[1], curZ := off[2]
        SleepCheck(180)
        p := LocatePrompt(name, tx, ty, 0.46, 0.26, true)
        if p {
            LogLine(Format("Align {}: prompt found after probing (dx={}ms dz={}ms).", name, curX, curZ))
            return p
        }
    }
    if (curZ != 0)
        HoldWalkMs(curZ > 0 ? Cfg.backKey : Cfg.forwardKey, Abs(curZ))
    if (curX != 0)
        HoldWalkMs(curX > 0 ? Cfg.leftKey : Cfg.rightKey, Abs(curX))
    SleepCheck(120)
    return 0
}

LocatePrompt(name, tx, ty, gateX, gateY, verifyText := false) {
    hwnd := WinExist(Cfg.window)
    if (!hwnd || !EnsureGdip())
        return 0
    boxes := []
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        if (cw < 200 || ch < 150)
            return 0
        hbm := OCR.CreateHBitmap(cx, cy, cw, ch, 0, 1)
        pBmp := 0
        if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
            return 0
        try {
            boxes := PromptBoxesInBitmap(pBmp, cw, ch)
        } finally {
            DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
        }
    } catch {
        return 0
    }
    groups := []
    for b in boxes {
        if (Abs(b.cx - tx) > gateX || Abs(b.cy - ty) > gateY)
            continue
        dupe := false
        for g in groups {
            if (Abs(g.cx - b.cx) < 0.07 && Abs(g.cy - b.cy) < 0.05) {
                dupe := true
                break
            }
        }
        if !dupe
            groups.Push(b)
    }
    if (groups.Length = 0)
        return 0
    if (groups.Length = 1 && !verifyText)
        return groups[1]
    for g in groups {
        if PromptTextMatches(name, g)
            return g
    }
    return 0
}

PromptTextMatches(name, box) {
    hwnd := WinExist(Cfg.window)
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        rx := Round(cx + cw * Max(0, box.x - 0.01)), ry := Round(cy + ch * Max(0, box.y - 0.01))
        rw := Round(cw * (box.w + 0.02)), rh := Round(ch * (box.h + 0.02))
        txt := OcrRectPadded(rx, ry, rw, rh, 2.5, 16)
        pat := (name = "Dough") ? "i)d[o0][uv][gqch]h?|tak[e3c]\s*d[o0][uv]"
            : (name = "Cutter") ? "i)c[uv]tt?[e3c]r|\bc[uv][tl1!i]\b|c[o0]{2}k[e3c]|tak[e3c]\s*c[o0]{2}k"
            : (name = "Oven") ? "i)[o0][uv][e3c]n|\bb[a4]k[e3c]\b"
            : "i)d[e3c]c[o0]r"
        return RegExMatch(txt, pat) > 0
    }
    return false
}

PromptBoxesInBitmap(pBmp, bw, bh) {
    rx0 := 0, rx1 := Round(bw * 0.99)
    ry0 := Round(bh * 0.24), ry1 := Round(bh * 0.78)
    step := Max(3, Round(bw / 256))
    cols := (rx1 - rx0) // step, rows := (ry1 - ry0) // step
    if (cols < 20 || rows < 10)
        return []
    rect := Buffer(16, 0), bmd := Buffer(32, 0)
    NumPut("int", 0, "int", 0, "int", bw, "int", bh, rect)
    if DllCall("gdiplus\GdipBitmapLockBits", "ptr", pBmp, "ptr", rect, "uint", 1, "int", 0x26200A, "ptr", bmd)
        return []
    W1 := cols + 1
    ii := Buffer(W1 * (rows + 1) * 4, 0)
    try {
        stride := NumGet(bmd, 8, "int")
        scan0 := NumGet(bmd, 16, "ptr")
        r := 0
        while (r < rows) {
            row := scan0 + (ry0 + r * step) * stride
            c := 0, rowSum := 0
            while (c < cols) {
                off := row + (rx0 + c * step) * 4
                mx := Max(NumGet(off, 0, "uchar"), NumGet(off, 1, "uchar"), NumGet(off, 2, "uchar"))
                if (mx >= 26 && mx <= 118)
                    rowSum += 1
                NumPut("int", NumGet(ii, (r * W1 + c + 1) * 4, "int") + rowSum, ii, ((r + 1) * W1 + c + 1) * 4)
                c += 1
            }
            r += 1
        }
    } finally {
        DllCall("gdiplus\GdipBitmapUnlockBits", "ptr", pBmp, "ptr", bmd)
    }
    boxH := Max(4, Round(0.090 * bh / step))
    best := []
    for wFrac in [0.095, 0.115, 0.135, 0.155, 0.175, 0.195, 0.215] {
        boxW := Max(6, Round(wFrac * bw / step))
        padC := 2, padR := 2
        r0 := padR
        while (r0 + boxH + padR <= rows) {
            c0 := padC
            while (c0 + boxW + padC <= cols) {
                s := NumGet(ii, ((r0 + boxH) * W1 + c0 + boxW) * 4, "int") - NumGet(ii, (r0 * W1 + c0 + boxW) * 4, "int")
                    - NumGet(ii, ((r0 + boxH) * W1 + c0) * 4, "int") + NumGet(ii, (r0 * W1 + c0) * 4, "int")
                fill := s / (boxW * boxH)
                if (fill >= 0.68) {
                    oc0 := c0 - padC, orr0 := r0 - padR, oc1 := c0 + boxW + padC, or1 := r0 + boxH + padR
                    so := NumGet(ii, (or1 * W1 + oc1) * 4, "int") - NumGet(ii, (orr0 * W1 + oc1) * 4, "int")
                        - NumGet(ii, (or1 * W1 + oc0) * 4, "int") + NumGet(ii, (orr0 * W1 + oc0) * 4, "int")
                    ringArea := (boxW + 2 * padC) * (boxH + 2 * padR) - boxW * boxH
                    ring := (so - s) / ringArea
                    score := fill - ring
                    if (ring <= 0.40 && score >= 0.20)
                        best.Push({score: score, fill: fill, c0: c0, r0: r0, bw: boxW, bh: boxH})
                }
                c0 += 2
            }
            r0 += 2
        }
    }
    n := best.Length
    i := 2
    while (i <= n) {
        key := best[i], j := i - 1
        while (j >= 1 && best[j].score < key.score) {
            best[j + 1] := best[j]
            j -= 1
        }
        best[j + 1] := key
        i += 1
    }
    out := []
    for cand in best {
        ccx := cand.c0 + cand.bw / 2, ccy := cand.r0 + cand.bh / 2
        dup := false
        for o in out {
            if (Abs(ccx - o.mx) < cand.bw * 0.6 && Abs(ccy - o.my) < cand.bh * 1.2) {
                dup := true
                break
            }
        }
        if dup
            continue
        yA := cand.r0, yB := cand.r0 + cand.bh
        left := cand.c0, right := cand.c0 + cand.bw
        Loop 14 {
            if (left - 1 < 0 || PromptIIColFill(ii, W1, left - 1, yA, yB) < 0.55)
                break
            left -= 1
        }
        Loop 14 {
            if (left >= right - 4 || PromptIIColFill(ii, W1, left, yA, yB) >= 0.45)
                break
            left += 1
        }
        Loop 14 {
            if (right + 1 > cols || PromptIIColFill(ii, W1, right, yA, yB) < 0.55)
                break
            right += 1
        }
        Loop 14 {
            if (right <= left + 4 || PromptIIColFill(ii, W1, right - 1, yA, yB) >= 0.45)
                break
            right -= 1
        }
        x0 := (rx0 + left * step) / bw, x1 := (rx0 + right * step) / bw
        y0 := (ry0 + cand.r0 * step) / bh, y1 := (ry0 + (cand.r0 + cand.bh) * step) / bh
        out.Push({x: x0, y: y0, w: x1 - x0, h: y1 - y0, cx: (x0 + x1) / 2, cy: (y0 + y1) / 2, fill: cand.fill, mx: ccx, my: ccy, bw: cand.bw, bh: cand.bh, score: cand.score})
        if (out.Length >= 3)
            break
    }
    return out
}

PromptIIColFill(ii, W1, col, yA, yB) {
    s := NumGet(ii, (yB * W1 + col + 1) * 4, "int") - NumGet(ii, (yA * W1 + col + 1) * 4, "int")
        - NumGet(ii, (yB * W1 + col) * 4, "int") + NumGet(ii, (yA * W1 + col) * 4, "int")
    return s / Max(1, yB - yA)
}

WalkToDoughStation() {
    HoldWalkMs(Cfg.forwardKey, Cfg.doughForwardMs)
    HoldWalkMs(Cfg.leftKey, Cfg.doughLeftMs)
    SleepCheck(300)
}

WalkSpawnToOven() {
    ovenFwd := Max(100, Cfg.doughForwardMs + Cfg.cutterForwardMs - Cfg.ovenBackMs + Cfg.ovenForwardMs)
    ovenDx := Cfg.cutterStepMs + Cfg.ovenStepMs - Cfg.doughLeftMs
    HoldWalkMs(Cfg.forwardKey, ovenFwd)
    if (ovenDx > 0)
        HoldWalkMs(Cfg.rightKey, ovenDx)
    else if (ovenDx < 0)
        HoldWalkMs(Cfg.leftKey, -ovenDx)
    SleepCheck(250)
}

ResetToOvenForRareCookie(rareHint, &loopsSinceReset) {
    LogLine("PRIORITY DOUGH: " rareHint " detected before Oven — teleport-resetting to guarantee alignment!")
    try Webhook.Event("BakerySafety", "Bakery: Priority dough detected", rareHint " dough spotted before Oven — resetting to spawn for guaranteed alignment.", 0x9B59B6, true, 15)
    Stats.phase := "teleporting"
    WriteState()
    TeleportToBakery()
    SetupCamera()
    SleepCheck(400)
    WalkSpawnToOven()
    loopsSinceReset := 0
    Stats.phase := "oven"
    WriteState()
}

WalkLeftToDoughStation() {
    global Stats
    extraLeft := Stats.HasOwnProp("shelfNudgeMs") ? Stats.shelfNudgeMs : 0
    Stats.shelfNudgeMs := 0
    totalLeft := Max(100, Cfg.shelfStepMs + Cfg.decorStepMs + Cfg.ovenStepMs + Cfg.cutterStepMs + Cfg.walkBackPadMs + extraLeft)
    netFwd := Cfg.cutterForwardMs - Cfg.ovenBackMs + Cfg.ovenForwardMs - Cfg.decorBackMs + Cfg.decorForwardMs + Cfg.shelfForwardMs
    backClear := 150 + Max(0, netFwd - 95)
    fwdReturn := Max(80, backClear - Max(0, netFwd - 25))
    HoldWalkMs(Cfg.backKey, backClear)
    HoldWalkMs(Cfg.leftKey, totalLeft)
    HoldWalkMs(Cfg.forwardKey, fwdReturn)
    SleepCheck(300)
}

TurnAround() {
    HoldKeyMs(Cfg.turnKey, Cfg.turn180Ms)
    SleepCheck(100)
}

; ----------------------------------------------- Bakery Helpers (Helper 5) --

SetHelper5State(enableSeller, closeAfter := true) {
    wantColor := enableSeller ? "red" : "green"
    if !OpenHelpersPopup(false) ; never walk off the Sell Counter while searching for the bench
        return false
    SleepCheck(250)
    CaptureFrame("helpers_open")
    cur := ReadHelper5ButtonColor()
    if (cur = wantColor) {
        LogLine("Helper 5 already " (enableSeller ? "enabled (Unequip)" : "disabled (Equip)") ".")
        if closeAfter
            CloseHelpersPopup()
        return true
    }
    if (cur = "") {
        LogLine("WARNING: Could not read Helper 5 button color.")
        if closeAfter
            CloseHelpersPopup()
        return false
    }
    ClickClientFrac(0.730, 0.625)
    tEnd := A_TickCount + 1500
    while (A_TickCount < tEnd) {
        SleepCheck(100)
        if (ReadHelper5ButtonColor() = wantColor) {
            CaptureFrame("helpers_after_toggle")
            if closeAfter
                CloseHelpersPopup()
            return true
        }
    }
    CaptureFrame("helpers_toggle_timeout")
    if closeAfter
        CloseHelpersPopup()
    return false
}

OpenHelpersPopup(allowSearch := true) {
    if IsHelpersPopupOpen()
        return true
    ; First try right at the arrival spot
    TapKey(Cfg.interactKey)
    SleepCheck(650)
    if IsHelpersPopupOpen()
        return true
    if !allowSearch
        return false

    ; Centered cross-search around the arrival spot (tracks net dx/dy in ms).
    ; If a probe hits the bench, stay there so benchToCounter leaves from the true bench.
    ; If all probes miss, undo net (dx, dy) so we never shove into the east wall and ruin Counter pathing.
    dx := 0, dy := 0
    probes := [
        {key: Cfg.leftKey,    ms: 180, ddx: -180, ddy: 0,    label: "left"},
        {key: Cfg.rightKey,   ms: 360, ddx: 360,  ddy: 0,    label: "right"},
        {key: Cfg.leftKey,    ms: 180, ddx: -180, ddy: 0,    label: "center"},
        {key: Cfg.backKey,    ms: 180, ddx: 0,    ddy: 180,  label: "back"},
        {key: Cfg.forwardKey, ms: 360, ddx: 0,    ddy: -360, label: "forward"}
    ]
    for p in probes {
        CheckFlags()
        HoldWalkMs(p.key, p.ms)
        dx += p.ddx, dy += p.ddy
        SleepCheck(150)
        if (p.label = "center")
            continue
        TapKey(Cfg.interactKey)
        SleepCheck(650)
        if IsHelpersPopupOpen() {
            if Cfg.trace
                LogLine("TRACE Helpers popup opened after probe '" p.label "' (dx=" dx ", dy=" dy ").")
            try Webhook.Event("BakeryRetry", "Bakery: Helpers bench drift recovered", "Opened Helpers GUI via '" p.label "' probe (dx=" dx "ms, dy=" dy "ms).", 0xFAA61A, false, 45)
            return true
        }
    }
    ; Undo remaining net offset back to arrival spot
    if (dx > 0)
        HoldWalkMs(Cfg.leftKey, dx)
    else if (dx < 0)
        HoldWalkMs(Cfg.rightKey, -dx)
    if (dy > 0)
        HoldWalkMs(Cfg.forwardKey, dy)
    else if (dy < 0)
        HoldWalkMs(Cfg.backKey, -dy)
    return false
}

CloseHelpersPopup() {
    ClickClientFrac(0.781, 0.317)
    SleepCheck(400)
    if IsHelpersPopupOpen() {
        ClickClientFrac(0.781, 0.317)
        SleepCheck(300)
    }
}

IsHelpersPopupOpen() {
    hwnd := WinExist(Cfg.window)
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        txt := OcrRectPadded(Round(cx + cw * 0.18), Round(cy + ch * 0.25), Round(cw * 0.64), Round(ch * 0.43), 1.5, 16)
        if RegExMatch(txt, "i)(?:bakery\s*help|sell\s*shelf|dough\s*station|cookie\s*cut|decoration\s*st|unequip|\bequip\b)")
            return true
        if Cfg.trace
            LogLine("TRACE Helpers popup miss [" RegExReplace(txt, "[\r\n]+", " | ") "]")
        return false
    }
    return false
}

; Copied from PresentDelivery.ahk MenuOpen() / MenuOpenTextMatch()
MenuOpenTextMatch(text) {
    return RegExMatch(text, "i)Te[l1]eport|Chr[il]stmas\s*E[vy]ent") > 0
        || (RegExMatch(text, "i)\bSpawn\b") > 0 && RegExMatch(text, "i)\b(?:E[vy]ent|Maps|Search)\b") > 0)
}

IsTeleportMenuOpen() {
    hwnd := WinExist(Cfg.window)
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        text := OCR.FromRect(Round(cx + cw * 0.20), Round(cy + ch * 0.18), Round(cw * 0.60), Round(ch * 0.62), {scale: 1.5}).Text
        if MenuOpenTextMatch(text)
            return true
        text2 := OCR.FromRect(Round(cx + cw * 0.24), Round(cy + ch * 0.22), Round(cw * 0.52), Round(ch * 0.52), {scale: 2.0}).Text
        if MenuOpenTextMatch(text2)
            return true
        if Cfg.trace
            LogLine("TRACE MenuOpen miss [" StrReplace(text, "`n", " | ") "] [" StrReplace(text2, "`n", " | ") "]")
        return false
    }
    return false
}

; Finds the Christmas Event green "Teleport" button, then returns the centroid of the
; golden Christmas Bakery coin icon directly above its right half. Works at any size/aspect.
FindBakeryCoinButton() {
    hwnd := WinExist(Cfg.window)
    if !hwnd
        return 0
    try {
        if (WinGetMinMax(hwnd) = -1)
            return 0
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
    } catch {
        return 0
    }
    if (cw < 200 || ch < 150 || !EnsureGdip())
        return 0
    hbm := OCR.CreateHBitmap(cx, cy, cw, ch, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return 0
    try {
        ; 1) Locate densest lime-green row inside Teleport modal's right side
        bestY := 0, bestCnt := 0
        yStart := Round(ch * 0.36), yEnd := Round(ch * 0.56)
        xStart := Round(cw * 0.50), xEnd := Round(cw * 0.74)
        y := yStart
        while (y < yEnd) {
            cnt := 0, x := xStart
            while (x < xEnd) {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", y, "uint*", &argb) = 0) {
                    r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                    if (g >= 210 && r >= 120 && r <= 195 && b <= 95)
                        cnt += 1
                }
                x += 2
            }
            if (cnt > bestCnt) {
                bestCnt := cnt
                bestY := y
            }
            y += 2
        }
        if (bestCnt < 12)
            return 0

        ; 2) Find horizontal span of the Teleport button on bestY
        tpL := xEnd, tpR := xStart, x := xStart
        while (x < xEnd) {
            argb := 0
            if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", bestY, "uint*", &argb) = 0) {
                r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                if (g >= 210 && r >= 120 && r <= 195 && b <= 95) {
                    if (x < tpL)
                        tpL := x
                    if (x > tpR)
                        tpR := x
                }
            }
            x += 1
        }
        if (tpR - tpL < 30)
            return 0

        ; 3) Walk upward to find the top edge of the Teleport button
        tpTop := bestY
        minTop := Round(ch * 0.30)
        while (tpTop > minTop) {
            cnt := 0, x := tpL
            while (x <= tpR) {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", tpTop, "uint*", &argb) = 0) {
                    r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                    if (g >= 210 && r >= 120 && r <= 195 && b <= 95)
                        cnt += 1
                }
                x += 3
            }
            if (cnt < 4)
                break
            tpTop -= 2
        }

        ; 4) Find golden coin cluster directly above the right half of Teleport button
        sx0 := Round(tpL + (tpR - tpL) * 0.52)
        sx1 := tpR + 6
        sy0 := Max(0, Round(tpTop - ch * 0.11))
        sy1 := tpTop
        sumX := 0, sumY := 0, hits := 0
        y := sy0
        while (y < sy1) {
            x := sx0
            while (x < sx1) {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", y, "uint*", &argb) = 0) {
                    r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                    if (r >= 145 && g >= 85 && g <= 205 && b <= 80 && (r - b) >= 85) {
                        sumX += x
                        sumY += y
                        hits += 1
                    }
                }
                x += 1
            }
            y += 1
        }
        if (hits < 25)
            return 0
        return {x: Round((sumX / hits) / cw, 4), y: Round((sumY / hits) / ch, 4), src: "auto"}
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
}

; Measured from 1024x768 trace (016_helpers_waiting): Unequip (enabled) = red, Equip (disabled) = green.
ReadHelper5ButtonColor() {
    counts := SampleRegionColors(0.695, 0.595, 0.065, 0.055)
    if !counts
        return ""
    if (counts.red >= 120 && counts.red > counts.green * 2)
        return "red"
    if (counts.green >= 120 && counts.green > counts.red * 2)
        return "green"
    return ""
}

; ----------------------------------------------------- OCR & pixel checks --

WaitCuttingDoneWithRetry() {
    tStart := A_TickCount
    tEnd := tStart + Cfg.cutterWaitMs
    retries := 0
    nextCheck := tStart + 500
    while (A_TickCount < tEnd) {
        CheckFlags()
        if (A_TickCount >= nextCheck) {
            state := CutterPromptState()
            if (state = "take")
                return true
            if (state = "cut" && retries < 2) {
                retries += 1
                Stats.retries += 1
                LogLine("Cutter: 'Cut' prompt still showing — retrying E (" retries "/2)...")
                try Webhook.Event("BakeryRetry", "Bakery: Cutter start retry", "'Cut' prompt stayed visible — retried E (" retries "/2).", 0xFAA61A, false, 45)
                TapKey(Cfg.interactKey)
                tEnd := A_TickCount + Cfg.cutterWaitMs
                nextCheck := A_TickCount + 550
                continue
            }
            nextCheck := A_TickCount + 350
        }
        SleepCheck(80)
    }
    return CutterPromptState() = "take"
}

; Reads the Cookie Cutter interaction prompt box (~x=0.25..0.47, y=0.43..0.56).
; Returns "take" when "Take Cookie" is visible, "cut" when "Cut" is visible, else "".
CutterPromptState() {
    hwnd := WinExist(Cfg.window)
    if !hwnd
        return ""
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        txt := OcrRectPadded(Round(cx + cw * 0.25), Round(cy + ch * 0.43), Round(cw * 0.22), Round(ch * 0.13), 2.5, 16)
        if RegExMatch(txt, "i)\btak[e3]\b")
            return "take"
        stripped := RegExReplace(txt, "i)c[uv]tt[e3]r", "")
        if RegExMatch(stripped, "i)\bc[uv][tl1!i]\b")
            return "cut"
    }
    return ""
}

; Waits inside the decorating cutscene (2200ms, so the initial "Decorate" prompt is gone and
; the camera is zoomed onto the table), then polls every 40ms (<2ms GDI+) for the dark
; "[E] Decoration Station / Take Cookie" box to reappear — immune to Helper 4's nametag overlap.
WaitDecoratingDone() {
    tStart := A_TickCount
    tEnd := tStart + Cfg.decorWaitMs
    retries := 0
    while (retries < 2) {
        SleepCheck(Min(500, Cfg.decorWaitMs))
        if !IsDecoratePromptVisible()
            break
        SleepCheck(120)
        if !IsDecoratePromptVisible()
            break
        retries += 1
        Stats.retries += 1
        LogLine("Decor: 'Decorate' prompt still visible — retrying E (" retries "/2)...")
        try Webhook.Event("BakeryRetry", "Bakery: Decor start retry", "Decorate prompt stayed visible — retried E (" retries "/2).", 0xFAA61A, false, 45)
        TapKey(Cfg.interactKey)
        tStart := A_TickCount
        tEnd := tStart + Cfg.decorWaitMs
    }
    remInit := Min(2200, Cfg.decorWaitMs) - (A_TickCount - tStart)
    if (remInit > 0)
        SleepCheck(remInit)
    while (A_TickCount < tEnd) {
        CheckFlags()
        pct := DecorPromptDarkPct()
        if (pct >= 0.08) {
            if Cfg.trace
                LogLine(Format("TRACE Decor Take ready at {}ms (dark={:.1f}%)", A_TickCount - tStart, pct * 100))
            return true
        }
        Sleep 80
    }
    if Cfg.trace
        LogLine("TRACE Decor wait hit ceiling (" Cfg.decorWaitMs "ms)")
    return false
}

IsDecoratePromptVisible() {
    hwnd := WinExist(Cfg.window)
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        txt := OcrRectPadded(Round(cx + cw * 0.38), Round(cy + ch * 0.28), Round(cw * 0.26), Round(ch * 0.14), 2.5, 16)
        return RegExMatch(txt, "i)\bd[e3]c[o0]rat[e3]\b") > 0
    }
    return false
}

DecorPromptDarkPct() {
    hwnd := WinExist(Cfg.window)
    if !hwnd || !EnsureGdip()
        return 0.0
    try {
        if (WinGetMinMax(hwnd) = -1)
            return 0.0
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
    } catch {
        return 0.0
    }
    rx := Round(cx + cw * 0.26), ry := Round(cy + ch * 0.29)
    rw := Max(4, Round(cw * 0.20)), rh := Max(4, Round(ch * 0.12))
    hbm := OCR.CreateHBitmap(rx, ry, rw, rh, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return 0.0
    dark := 0, tot := 0
    try {
        y := 0
        while (y < rh) {
            x := 0
            while (x < rw) {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", y, "uint*", &argb) = 0) {
                    r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                    mx := Max(r, Max(g, b)), mn := Min(r, Min(g, b))
                    if (mx <= 95 && (mx - mn) <= 25)
                        dark += 1
                    tot += 1
                }
                x += 3
            }
            y += 3
        }
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
    return tot > 0 ? dark / tot : 0.0
}

; Tracks the oven baking bar directly: locks onto the solid lime-green "Perfect!" target
; rectangle once baking starts (x=0.45..0.67, y=0.18..0.38, left of "Current Cookie"),
; then triggers the moment the white vertical slider bar enters [zone.x0, zone.x1].
; Immune to OCR misreads on 800x600 and decorative green arch lights; ~1ms per poll.
WaitOvenPerfect(timeoutMs := 12000) {
    SleepCheck(150)
    tStart := A_TickCount
    tEnd := tStart + timeoutMs
    zone := 0
    mid1 := false, mid2 := false
    retries := 0
    nextRetry := 1400
    while (A_TickCount < tEnd) {
        CheckFlags()
        elapsed := A_TickCount - tStart
        if !zone {
            zone := FindOvenGreenZone(true)
            if (zone && Cfg.trace)
                LogLine(Format("TRACE Oven zone locked x=({:.4f}..{:.4f}) y=({:.4f}..{:.4f}) cols={}", zone.fx0, zone.fx1, zone.fyS, zone.fyE, zone.cols))
            else if (!zone && retries < 2 && elapsed >= nextRetry) {
                retries += 1
                Stats.retries += 1
                nextRetry := elapsed + 1400
                LogLine("Oven: baking bar not detected yet — retrying E (" retries "/2)...")
                try Webhook.Event("BakeryRetry", "Bakery: Oven start retry", "Baking bar not detected — retried E (" retries "/2).", 0xFAA61A, false, 45)
                AlignStation("Oven", retries = 1)
                TapKey(Cfg.interactKey)
            }
        } else {
            hitX := OvenSliderInZone(zone, true)
            if (hitX >= 0) {
                if Cfg.trace
                    LogLine(Format("TRACE Oven slider hit at fx={:.4f} (zone {:.4f}..{:.4f})", hitX, zone.fx0, zone.fx1))
                return {ok: true, zoneMid: (zone.fx0 + zone.fx1) / 2, zoneY0: zone.fyS, zoneCols: zone.cols}
            }
        }
        if (!mid1 && elapsed >= 1000) {
            mid1 := true
            CaptureFrame("st3_oven_mid_1")
        } else if (!mid2 && elapsed >= 2200) {
            mid2 := true
            CaptureFrame("st3_oven_mid_2")
        }
        Sleep 12
    }
    if Cfg.trace
        LogLine("TRACE Oven timeout (zoneLocked=" (zone ? "1" : "0") ")")
    return {ok: false, zoneMid: zone ? (zone.fx0 + zone.fx1) / 2 : -1, zoneY0: zone ? zone.fyS : -1, zoneCols: zone ? zone.cols : 0}
}

FindOvenGreenZone(relaxed := false) {
    hwnd := WinExist(Cfg.window)
    if !hwnd
        return 0
    try {
        if (WinGetMinMax(hwnd) = -1)
            return 0
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
    } catch {
        return 0
    }
    if (cw < 200 || ch < 150 || !EnsureGdip())
        return 0
    rx := Round(cx + cw * 0.05), ry := Round(cy + ch * 0.105)
    rw := Max(4, Round(cw * 0.948)), rh := Max(4, Round(ch * (relaxed ? 0.185 : 0.275)))
    cardX0 := Round(cw * 0.680) - (rx - cx)
    cardX1 := Round(cw * 0.870) - (rx - cx)
    hbm := OCR.CreateHBitmap(rx, ry, rw, rh, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return 0
    try {
        minRun := relaxed ? Max(20, Round(ch * 0.026)) : Max(10, Round(ch * 0.032))
        minCols := relaxed ? 6 : 3
        cands := []
        curStart := -1, curEnd := -1, curSumYS := 0, curSumYE := 0, curCols := 0
        x := 0
        while (x < rw) {
            if (x >= cardX0 && x <= cardX1) {
                if (curCols >= minCols)
                    cands.Push({x0: curStart, x1: curEnd, yS: Round(curSumYS / curCols), yE: Round(curSumYE / curCols), cols: curCols})
                curCols := 0
                x := cardX1 + 2
                continue
            }
            run := 0, maxRun := 0, rStart := 0, bYS := 0, bYE := 0
            y := 0
            while (y < rh) {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", y, "uint*", &argb) = 0) {
                    r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                    if (g >= 180 && (g - r) >= 45 && (g - b) >= 70) {
                        if (run = 0)
                            rStart := y
                        run += 1
                        if (run > maxRun) {
                            maxRun := run
                            bYS := rStart
                            bYE := y
                        }
                    } else {
                        run := 0
                    }
                }
                y += 1
            }
            if (maxRun >= minRun) {
                if (curCols > 0 && x - curEnd <= 4) {
                    curEnd := x
                    curCols += 1
                    curSumYS += bYS
                    curSumYE += bYE
                } else {
                    if (curCols >= minCols)
                        cands.Push({x0: curStart, x1: curEnd, yS: Round(curSumYS / curCols), yE: Round(curSumYE / curCols), cols: curCols})
                    curStart := x, curEnd := x, curCols := 1, curSumYS := bYS, curSumYE := bYE
                }
            }
            x += 2
        }
        if (curCols >= minCols)
            cands.Push({x0: curStart, x1: curEnd, yS: Round(curSumYS / curCols), yE: Round(curSumYE / curCols), cols: curCols})
        bestCols := 0, best := 0
        maxBorderDy := Max(6, Round(ch * 0.012))
        sideOff := Max(6, Round(cw * 0.008))
        for cand in cands {
            if (cand.cols <= bestCols)
                continue
            if (relaxed && !OvenCandHasBarFrame(pBmp, rw, rh, cand, maxBorderDy, sideOff))
                continue
            bestCols := cand.cols
            best := cand
        }
        if !best
            return 0
        gx0 := rx + best.x0, gx1 := rx + best.x1
        gyS := ry + best.yS, gyE := ry + best.yE
        return {
            x0: gx0, x1: gx1, yS: gyS, yE: gyE,
            fx0: (gx0 - cx) / cw, fx1: (gx1 - cx) / cw,
            fyS: (gyS - cy) / ch, fyE: (gyE - cy) / ch,
            cx: cx, cw: cw, cols: best.cols
        }
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
}

OvenCandHasBarFrame(pBmp, rw, rh, cand, maxBorderDy := 8, sideOff := 8) {
    midX := (cand.x0 + cand.x1) // 2
    midY := (cand.yS + cand.yE) // 2
    topDark := false, botDark := false
    dy := 1
    while (dy <= maxBorderDy) {
        if (!topDark && cand.yS - dy >= 0) {
            argb := 0
            if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", midX, "int", cand.yS - dy, "uint*", &argb) = 0) {
                r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                if (r <= 110 && g <= 90 && b <= 95 && (r + g + b) <= 230)
                    topDark := true
            }
        }
        if (!botDark && cand.yE + dy < rh) {
            argb := 0
            if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", midX, "int", cand.yE + dy, "uint*", &argb) = 0) {
                r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                if (r <= 110 && g <= 90 && b <= 95 && (r + g + b) <= 230)
                    botDark := true
            }
        }
        if (topDark && botDark)
            break
        dy += 1
    }
    if (!topDark || !botDark)
        return false
    for sx in [cand.x0 - sideOff, cand.x1 + sideOff] {
        if (sx < 0 || sx >= rw)
            continue
        argb := 0
        if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", sx, "int", midY, "uint*", &argb) = 0) {
            r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
            if (r >= 210 && g >= 150 && b <= 105)
                return true
        }
    }
    return false
}

OvenSliderInZone(zone, relaxed := false) {
    if !EnsureGdip()
        return -1
    rw := Max(2, zone.x1 - zone.x0 + 1)
    rh := Max(4, zone.yE - zone.yS + 1)
    startX := Min(rw - 1, Max(0, Round((zone.x1 - zone.x0) * 0.20)))
    hbm := OCR.CreateHBitmap(zone.x0, zone.yS, rw, rh, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return -1
    try {
        rows := relaxed ? [0, Min(rh - 1, 1), rh // 2, Max(0, rh - 2), rh - 1] : [Min(rh - 1, 2), rh // 2, Max(0, rh - 3)]
        x := startX
        while (x < rw) {
            hits := 0
            for ry in rows {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", ry, "uint*", &argb) = 0) {
                    r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                    if (r >= 225 && g >= 225 && b >= 225)
                        hits += 1
                }
            }
            if (hits >= (relaxed ? 3 : 2))
                return (zone.x0 + x - zone.cx) / zone.cw
            x += 1
        }
        return -1
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
}

ReadCookieValue() {
    global LastCookieCardText
    LastCookieCardText := ""
    hwnd := WinExist(Cfg.window)
    if !hwnd
        return -1
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        crx := Round(cx + cw * 0.685), cry := Round(cy + ch * 0.115)
        crw := Round(cw * 0.180), crh := Round(ch * 0.235)

        rowTxt := OcrRectPadded(Round(cx + cw * 0.680), Round(cy + ch * 0.245), Round(cw * 0.180), Round(ch * 0.095), 2.5, 20)
        v := ParseCookieValue(rowTxt, true)
        if (v >= 0) {
            if Cfg.trace
                LogLine("TRACE CookieVal row=" v " [" RegExReplace(rowTxt, "[\r\n]+", " | ") "]")
            return v
        }

        passes := [
            {name: "card25",  x: crx, y: cry, w: crw, h: crh, sc: 2.5, pad: 20},
            {name: "lines25", x: Round(cx + cw * 0.742), y: Round(cy + ch * 0.158), w: Round(cw * 0.122), h: Round(ch * 0.105), sc: 2.5, pad: 24},
            {name: "card35",  x: crx, y: cry, w: crw, h: crh, sc: 3.5, pad: 20}
        ]
        best3 := 0, dbg := "", allMulti := ""
        for p in passes {
            txt := OcrRectPadded(p.x, p.y, p.w, p.h, p.sc, p.pad)
            flat := Trim(RegExReplace(txt, "[\r\n]+", " "))
            allMulti .= flat " "
            vp := ParseCookieValue(txt, true)
            if (vp >= 0) {
                if Cfg.trace
                    LogLine("TRACE CookieVal " p.name "_val=" vp " [" flat "]")
                return vp
            }
            m := ParseCookieMultipliers(txt)
            if (m.cnt >= 3) {
                best3 := {name: p.name, val: m.val, vals: m.vals, txt: flat}
                break
            }
            if Cfg.trace
                dbg .= p.name "=[" flat "] "
        }

        lx := Round(cx + cw * 0.742), lw := Round(cw * 0.122)
        if best3 {
            if (best3.vals[1] < 1000 && IsStarlightDoughText(best3.txt " " allMulti)) {
                Stats.ocrFixes += 1
                if Cfg.trace
                    LogLine(Format("TRACE CookieVal L1_starlight {} -> 1000 [{}]", best3.vals[1], best3.txt))
                try Webhook.Event("BakeryOcrNote", "Bakery: Starlight x1,000 detected", Format("Used name fallback {} -> 1000 (from '{}').", best3.vals[1], best3.txt), 0x3498DB, false, 30)
                best3.vals[1] := 1000
                best3.val := Round(best3.vals[1] * best3.vals[2] * best3.vals[3])
            } else if (best3.vals[1] <= 1 || (best3.vals[1] < 100 && RegExMatch(best3.txt " " allMulti, "i)[x×*#]\s*[til|]?\s*" best3.vals[1] "\s*[,.'\s]\s*[0oOqQdDa@]{2,3}"))) {
                isTruncThousands := (best3.vals[1] > 1)
                l1Check := -1, l1CheckTxt := ""
                for scTry in [5.0, 4.5, 3.5] {
                    l1CheckTxt := Trim(RegExReplace(OcrRectPadded(lx, Round(cy + ch * 0.158), lw, Round(ch * 0.036), scTry, 24), "[\r\n]+", " "))
                    l1Check := ParseSingleLineMultiplier(l1CheckTxt)
                    if (l1Check >= 1000 || (!isTruncThousands && l1Check > 1) || IsStarlightDoughText(l1CheckTxt))
                        break
                }
                if (IsStarlightDoughText(l1CheckTxt)) {
                    Stats.ocrFixes += 1
                    best3.vals[1] := 1000
                    best3.val := Round(best3.vals[1] * best3.vals[2] * best3.vals[3])
                } else if (l1Check >= 1000 || (!isTruncThousands && l1Check > 1)) {
                    Stats.ocrFixes += 1
                    best3.vals[1] := l1Check
                    best3.val := Round(best3.vals[1] * best3.vals[2] * best3.vals[3])
                } else if (isTruncThousands || l1Check <= 0 || RegExMatch(l1CheckTxt, "i)\d\s*[,.]?\s*[0oOqQdDa@]{2,3}")) {
                    LogLine(Format("SAFETY: Rejecting suspicious L1={} read [{} | L1={}] — treating as unreadable.", best3.vals[1], best3.txt, l1CheckTxt))
                    return -1
                }
            }
            hasMissingCloseParen := RegExMatch(best3.txt, "i)x\s*" best3.vals[2] "(?!\s*[,.'`"~]*\))") > 0
            hasTrailingDotParen := RegExMatch(best3.txt, "i)x\s*\d+\s*[.,']\s*\)") > 0
            hasCard35LeadingOne := (best3.name = "card35" && RegExMatch(best3.txt, "i)x\s*1\d{2}\s*[.,']\s*\)") > 0)
            hasSuspectL2 := (best3.name = "card35" || best3.vals[2] >= 100 || hasMissingCloseParen || RegExMatch(best3.txt, "i)x\s*1\d{2}\s*[.,']"))
            if hasSuspectL2 {
                l2 := -1, l2Txt := ""
                for scTry in [5.0, 4.5, 3.5] {
                    l2Txt := Trim(RegExReplace(OcrRectPadded(lx, Round(cy + ch * 0.191), lw, Round(ch * 0.037), scTry, 24), "[\r\n]+", " "))
                    l2 := ParseSingleLineMultiplier(l2Txt)
                    if (l2 > 0)
                        break
                }
                if (l2 > 0 && l2 != best3.vals[2]) {
                    isLeadingOne := (best3.vals[2] = 100 + l2)
                    isParenAsDigit := (best3.vals[2] >= 100 && Floor(best3.vals[2] / 10) = l2)
                    hasConfirmedUpFix := (l2 > best3.vals[2] && hasMissingCloseParen && RegExMatch(l2Txt, "i)[x×*#]\s*[til|]?\s*" l2 "\s*[,.'`"~]*\)") > 0)
                    shapeInfo := DetectShapeFromText(best3.txt " " allMulti)
                    isShapeProtected := (shapeInfo && shapeInfo.val >= 100 && best3.vals[2] = shapeInfo.val)
                    canFixDown := (!isShapeProtected && l2 < best3.vals[2] && (isLeadingOne || isParenAsDigit || hasMissingCloseParen || best3.name = "card35" || hasTrailingDotParen))
                    if (canFixDown || hasConfirmedUpFix) {
                        Stats.ocrFixes += 1
                        if Cfg.trace
                            LogLine(Format("TRACE CookieVal L2_fix {} -> {} (L2=[{}])", best3.vals[2], l2, l2Txt))
                        try Webhook.Event("BakeryOcrNote", "Bakery: OCR auto-corrected L2", Format("Corrected shape mult {} -> {} (from '{}').", best3.vals[2], l2, l2Txt), 0x3498DB, false, 30)
                        best3.vals[2] := l2
                        best3.val := Round(best3.vals[1] * best3.vals[2] * best3.vals[3])
                    } else if Cfg.trace {
                        LogLine(Format("TRACE CookieVal L2_ignore {} -> {} (L2=[{}])", best3.vals[2], l2, l2Txt))
                    }
                } else if (l2 <= 0 && (hasCard35LeadingOne || (best3.vals[2] >= 100 && Mod(best3.vals[2], 10) = 1 && hasMissingCloseParen))) {
                    if Cfg.trace
                        LogLine(Format("TRACE CookieVal reject suspect L2={} [{}]", best3.vals[2], best3.txt))
                    return -1
                }
            }
            hiShape := DetectShapeFromText(best3.txt " " allMulti)
            if (hiShape && hiShape.val >= 100 && best3.vals[2] < hiShape.val) {
                l2Fix := -1
                for scTry in [5.0, 4.5, 3.5] {
                    l2Fix := ParseSingleLineMultiplier(OcrRectPadded(lx, Round(cy + ch * 0.191), lw, Round(ch * 0.037), scTry, 24))
                    if (l2Fix >= hiShape.val)
                        break
                }
                newL2 := (l2Fix >= hiShape.val) ? l2Fix : hiShape.val
                Stats.ocrFixes += 1
                if Cfg.trace
                    LogLine(Format("TRACE CookieVal shape_upgrade {} {} -> {}{}", hiShape.name, best3.vals[2], newL2, (l2Fix >= hiShape.val) ? " (L2 OCR)" : " (fallback)"))
                try Webhook.Event("BakeryOcrNote", "Bakery: Rare shape upgraded", Format("{} shape {} -> {} ({}).", hiShape.name, best3.vals[2], newL2, (l2Fix >= hiShape.val) ? "re-check" : "name fallback"), 0x3498DB, false, 30)
                best3.vals[2] := newL2
                best3.val := Round(best3.vals[1] * best3.vals[2] * best3.vals[3])
            }
            if Cfg.trace
                LogLine("TRACE CookieVal " best3.name "_mult3=" best3.val " [" best3.txt "]")
            return best3.val
        }

        l1Txt := Trim(RegExReplace(OcrRectPadded(lx, Round(cy + ch * 0.158), lw, Round(ch * 0.036), 5.0, 24), "[\r\n]+", " "))
        l2Txt := Trim(RegExReplace(OcrRectPadded(lx, Round(cy + ch * 0.191), lw, Round(ch * 0.037), 5.0, 24), "[\r\n]+", " "))
        l3Txt := Trim(RegExReplace(OcrRectPadded(lx, Round(cy + ch * 0.224), lw, Round(ch * 0.037), 5.0, 24), "[\r\n]+", " "))
        l1 := ParseSingleLineMultiplier(l1Txt)
        l2 := ParseSingleLineMultiplier(l2Txt)
        l3 := ParseSingleLineMultiplier(l3Txt)
        allTxt := allMulti l1Txt " " l2Txt " " l3Txt
        LastCookieCardText := allTxt
        if (l1 < 1000 && IsStarlightDoughText(allTxt)) {
            l1 := 1000
            Stats.ocrFixes += 1
            if Cfg.trace
                LogLine("TRACE CookieVal dough_fallback: Starlight -> x1000")
            try Webhook.Event("BakeryOcrNote", "Bakery: Starlight x1,000 detected", "Used name fallback -> x1000 multiplier.", 0x3498DB, false, 30)
        }
        shapeHit := DetectShapeFromText(l2Txt)
        if !shapeHit
            shapeHit := DetectShapeFromText(allTxt)
        if (shapeHit && (l2 <= 0 || (shapeHit.val >= 100 && l2 < shapeHit.val))) {
            l2 := shapeHit.val
            Stats.ocrFixes += 1
            if Cfg.trace
                LogLine(Format("TRACE CookieVal shape_fallback: {} -> x{}", shapeHit.name, shapeHit.val))
            try Webhook.Event("BakeryOcrNote", "Bakery: " shapeHit.name " detected", Format("Used name fallback -> x{} multiplier.", shapeHit.val), 0x3498DB, false, 30)
        }
        if (l1 > 0 && l2 > 0 && l3 <= 0) {
            if RegExMatch(allTxt, "i)(?:p[e3]rf[e3]ct?|bak[e3]d|b[uv]rnt|raw)\s*(?:\(|[\s'`"~])?[•·,.'`"~-]?\s*[x×*#]\s*[til|]?\s*(\d{1,3}(?:,\d{3})+(?:\.\d+)?|[\d0oO]+\.\d+|\d+|[1lI|](?=\s*[,.'`"~]*\)))", &l3m)
                l3 := ParseMultiplierNumber(l3m[1])
            else if (RegExMatch(allTxt, "i)\bbak[e3]d\b") && !RegExMatch(allTxt, "i)(?:p[e3]rf[e3]c|raw|b[uv]rnt)")) {
                l3 := 1
                Stats.ocrFixes += 1
                if Cfg.trace
                    LogLine("TRACE CookieVal bake_fallback: Baked -> x1")
            } else if (RegExMatch(allTxt, "i)\bb[uv]rnt\b") && !RegExMatch(allTxt, "i)(?:p[e3]rf[e3]c|raw|bak[e3]d)")) {
                l3 := 0.15
                Stats.ocrFixes += 1
                if Cfg.trace
                    LogLine("TRACE CookieVal bake_fallback: Burnt -> x0.15")
            } else if (!RegExMatch(allTxt, "i)(?:p[e3]rf[e3]c|raw|bak[e3]d)") && IsBurntBakeLine(lx, Round(cy + ch * 0.224), lw, Round(ch * 0.037))) {
                l3 := 0.15
                Stats.ocrFixes += 1
                if Cfg.trace
                    LogLine("TRACE CookieVal bake_color_fallback: Burnt -> x0.15")
            }
        }
        if (l1 > 0 && l2 > 0 && l3 > 0) {
            prod := Round(l1 * l2 * l3)
            if Cfg.trace
                LogLine(Format("TRACE CookieVal perline_mult3={} [{} | {} | {}]", prod, l1Txt, l2Txt, l3Txt))
            return prod
        }

        if Cfg.trace {
            LogLine(Format("TRACE CookieVal fail row=[{}] {} perline=[{} | {} | {}]", RegExReplace(rowTxt, "[\r\n]+", " | "), dbg, l1Txt, l2Txt, l3Txt))
            try {
                dir := BakeryFramesDir()
                EnsureDir(dir)
                hbm := OCR.CreateHBitmap(crx, cry, crw, crh, 0, 1)
                SaveHBitmapPng(hbm, dir "\val_card_1x.png")
            }
        }
    }
    return -1
}

IsBurntBakeLine(rx, ry, rw, rh) {
    if (rw < 8 || rh < 4 || !EnsureGdip())
        return false
    hbm := OCR.CreateHBitmap(rx, ry, rw, rh, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return false
    try {
        return IsBurntBakeLineBitmap(pBmp, rw, rh)
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
}

IsBurntBakeLineBitmap(pBmp, bw, bh) {
    rect := Buffer(16, 0), bmd := Buffer(32, 0)
    NumPut("int", 0, "int", 0, "int", bw, "int", bh, rect)
    if DllCall("gdiplus\GdipBitmapLockBits", "ptr", pBmp, "ptr", rect, "uint", 1, "int", 0x26200A, "ptr", bmd)
        return false
    tot := 0, green := 0, red := 0, blue := 0, brown := 0, black := 0
    try {
        stride := NumGet(bmd, 8, "int")
        scan0 := NumGet(bmd, 16, "ptr")
        loop bh {
            row := scan0 + (A_Index - 1) * stride
            loop bw {
                off := row + (A_Index - 1) * 4
                bC := NumGet(off, 0, "uchar"), gC := NumGet(off, 1, "uchar"), rC := NumGet(off, 2, "uchar")
                tot += 1
                if (rC >= 235 && gC >= 220 && bC >= 180)
                    continue
                if (gC >= 160 && gC - rC >= 35 && gC - bC >= 35)
                    green += 1
                else if (rC >= 180 && rC - gC >= 50)
                    red += 1
                else if (bC >= 170 && bC - rC >= 40)
                    blue += 1
                else if (rC <= 45 && gC <= 45 && bC <= 45)
                    black += 1
                else if (rC >= 55 && rC <= 165 && gC >= 40 && gC <= 145 && bC >= 30 && bC <= 130 && rC >= bC && rC - bC <= 55)
                    brown += 1
            }
        }
    } finally {
        DllCall("gdiplus\GdipBitmapUnlockBits", "ptr", pBmp, "ptr", bmd)
    }
    return tot > 0 && (green / tot) < 0.02 && (red / tot) < 0.05 && (blue / tot) < 0.02 && (brown / tot) >= 0.055 && (black / tot) >= 0.050
}

DetectRareDoughHint(text) {
    s := Trim(RegExReplace(String(text), "[\r\n]+", " "))
    if (s = "")
        return ""
    if (IsStarlightDoughText(s) || RegExMatch(s, "i)(?:\(|[\s'`"~])[•·,.'`"~-]?\s*[x×*#]\s*(?:[til|](?=\s*[\d0oO]))?(1[,.\s]?[0oO]{3})(?!\d)"))
        return "Starlight"
    if IsEnchantedDoughText(s)
        return "Enchanted"
    return ""
}

ReadCookieDoughHint() {
    hwnd := WinExist(Cfg.window)
    if !hwnd
        return ""
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        lx := Round(cx + cw * 0.748), ly := Round(cy + ch * 0.153)
        lw := Round(cw * 0.106), lh := Round(ch * 0.042)
        sc := Max(5.5, Min(8.0, Round(6560 / Max(400, cw), 1)))
        txt := Trim(RegExReplace(OcrRectPadded(lx, ly, lw, lh, sc, 24), "[\r\n]+", " "))
        hint := DetectRareDoughHint(txt)
        if Cfg.trace && (hint != "")
            LogLine(Format("TRACE PreOvenHint={} [{}]", hint, txt))
        return hint
    }
    return ""
}

IsHighValueCardHint(text) {
    if (DetectRareDoughHint(text) != "")
        return true
    sh := DetectShapeFromText(text)
    return IsObject(sh) && sh.val >= 80
}

OcrRectPadded(rx, ry, rw, rh, scale := 2.5, pad := 20) {
    res := OcrRectResult(rx, ry, rw, rh, scale, pad)
    return IsObject(res) ? res.obj.Text : ""
}

OcrRectResult(rx, ry, rw, rh, scale := 2.5, pad := 20) {
    if (rw < 4 || rh < 4 || !EnsureGdip())
        return 0
    hbm := OCR.CreateHBitmap(rx, ry, rw, rh, 0, 1)
    return OcrRectResultFromHbm(hbm.ptr, rw, rh, scale, pad)
}

OcrRectResultFromHbm(hbmPtr, rw, rh, scale := 2.5, pad := 20) {
    if (!hbmPtr || rw < 4 || rh < 4 || !EnsureGdip())
        return 0
    pSrc := 0, pDst := 0, pGfx := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbmPtr, "ptr", 0, "ptr*", &pSrc) || !pSrc)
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

CaptureWindowRectHbm(hwnd, rx0, ry0, rw, rh) {
    if (!hwnd || rw <= 0 || rh <= 0)
        return 0
    hdcWin := DllCall("user32\GetDC", "ptr", 0, "ptr")
    hdcMem := DllCall("gdi32\CreateCompatibleDC", "ptr", hdcWin, "ptr")
    hbm := DllCall("gdi32\CreateCompatibleBitmap", "ptr", hdcWin, "int", rw, "int", rh, "ptr")
    oldObj := DllCall("gdi32\SelectObject", "ptr", hdcMem, "ptr", hbm, "ptr")
    ok := false
    try {
        WinGetPos &wx, &wy, &ww, &wh, "ahk_id " hwnd
        if (ww > 0 && wh > 0) {
            hdcFull := DllCall("gdi32\CreateCompatibleDC", "ptr", hdcWin, "ptr")
            hbmFull := DllCall("gdi32\CreateCompatibleBitmap", "ptr", hdcWin, "int", ww, "int", wh, "ptr")
            oldFull := DllCall("gdi32\SelectObject", "ptr", hdcFull, "ptr", hbmFull, "ptr")
            printed := DllCall("user32\PrintWindow", "ptr", hwnd, "ptr", hdcFull, "uint", 2, "int")
            if printed {
                DllCall("gdi32\BitBlt", "ptr", hdcMem, "int", 0, "int", 0, "int", rw, "int", rh, "ptr", hdcFull, "int", rx0 - wx, "int", ry0 - wy, "uint", 0x00CC0020)
                ok := true
            }
            DllCall("gdi32\SelectObject", "ptr", hdcFull, "ptr", oldFull, "ptr")
            DllCall("gdi32\DeleteObject", "ptr", hbmFull)
            DllCall("gdi32\DeleteDC", "ptr", hdcFull)
        }
    } catch {
        ok := false
    }
    DllCall("gdi32\SelectObject", "ptr", hdcMem, "ptr", oldObj, "ptr")
    DllCall("gdi32\DeleteDC", "ptr", hdcMem)
    DllCall("user32\ReleaseDC", "ptr", 0, "ptr", hdcWin)
    if !ok {
        DllCall("gdi32\DeleteObject", "ptr", hbm)
        return 0
    }
    return hbm
}

IsGingerbreadHouseText(text) {
    return RegExMatch(String(text), "i)g[il1t'`,.`"]?n[gq0o][e3o•·\?]?[ro]b[ro][e3o0][ao0][od]\s*h[o0][uv][st][e3o0qa]") > 0
}

DetectShapeFromText(text) {
    s := String(text)
    if (IsGingerbreadHouseText(s) || RegExMatch(s, "i)\bh[o0][uv][st][e3o0qa]\b|h[o0][uv]'?[q0o]\s*\("))
        return {name: "Gingerbread House", val: 150, confirmed: true}
    if RegExMatch(s, "i)t[uv]t[e3][l1]")
        return {name: "Tutel", val: 3000, confirmed: true}
    if RegExMatch(s, "i)\bs[ao]nt[ao]\b")
        return {name: "Santa", val: 500, confirmed: true}
    if RegExMatch(s, "i)chr[il1]st?m[ao]s\s*tr[e3]{2}|\btr[e3]{2}\b")
        return {name: "Christmas Tree", val: 80, confirmed: true}
    if RegExMatch(s, "i)r[e3][il1]nd[e3]{2}r")
        return {name: "Reindeer", val: 40, confirmed: true}
    if RegExMatch(s, "i)sn[o0]w\s*f[l1]ak[e3]")
        return {name: "Snowflake", val: 30, confirmed: true}
    if RegExMatch(s, "i)(?<![A-Za-z])st[ao]r(?![A-Za-z])")
        return {name: "Star", val: 20, confirmed: true}
    if RegExMatch(s, "i)g[il1t'`,.`"]?n[gq0o][e3o•·\?]?[ro]b[ro][e3o0][ao0][od]\s*m[ao]n")
        return {name: "Gingerbread Man", val: 15, confirmed: true}
    if RegExMatch(s, "i)\bc[il1]rc[l1][e3]\b")
        return {name: "Circle", val: 10, confirmed: true}
    return 0
}

IsStarlightDoughText(text) {
    return RegExMatch(String(text), "i)st[ao]r\s*l[il1!|]g?h?t") > 0
}

IsEnchantedDoughText(text) {
    return RegExMatch(String(text), "i)[e3c]nch[aoe3c]n[tl1][e3c][od]") > 0
}

ParseMultiplierNumber(raw) {
    s := Trim(String(raw))
    if RegExMatch(s, "^[lI|]$")
        return 1
    if RegExMatch(s, "i)^(?:\d{1,3}[,.\s][0oO]{3}|\d{1,3}\.\d{3})$")
        s := RegExReplace(RegExReplace(s, "[,.\s]", ""), "i)o", "0")
    else if RegExMatch(s, "i)^[0oO]+\.\d+$")
        s := RegExReplace(s, "i)o", "0")
    else
        s := StrReplace(StrReplace(s, ",", ""), " ", "")
    return IsNumber(s) ? Number(s) : -1
}

ParseCookieMultipliers(text) {
    s := RegExReplace(String(text), "[\r\n]+", " ")
    pos := 1, prod := 1.0, cnt := 0, vals := []
    pat := "i)(?:\(|[\s'`"~])[•·,.'`"~-]?\s*[x×*#]\s*(?:[til|](?=\s*[\d0oO])|[•·,.'`"~-])?\s*(\d{1,3}(?:,\d{3})+(?:\.\d+)?|\d{1,3}[,.\s][0oO]{3}(?!\d)|\d{1,3}\.\d{3}(?!\d)|[\d0oO]+\.\d+|\d+|[lI|](?=\s*[,.'`"~]*\)))\s*[,.'`"~]*\)?"
    while RegExMatch(s, pat, &m, pos) {
        n := ParseMultiplierNumber(m[1])
        if (n > 0) {
            prod *= n
            cnt += 1
            vals.Push(n)
        }
        pos := m.Pos + m.Len
    }
    return {val: cnt >= 2 ? Round(prod) : -1, cnt: cnt, vals: vals}
}

ParseSingleLineMultiplier(text) {
    s := Trim(RegExReplace(String(text), "[\r\n]+", " "))
    if RegExMatch(s, "i)(?:\(|[\s'`"~])[•·,.'`"~-]?\s*[x×*#]\s*(?:[til|](?=\s*[\d0oO])|[•·,.'`"~-])?\s*(\d{1,3}(?:,\d{3})+(?:\.\d+)?|\d{1,3}[,.\s][0oO]{3}(?!\d)|\d{1,3}\.\d{3}(?!\d)|[\d0oO]+\.\d+|\d+|[lI|](?=\s*[,.'`"~]*\)))\s*[,.'`"~]*\)?", &m) {
        n := ParseMultiplierNumber(m[1])
        if (n > 0)
            return n
    }
    if RegExMatch(s, "i)[('`"~\[\{]\s*[•·,.'`"~-]?\s*(\d{1,3}(?:,\d{3})+(?:\.\d+)?|\d{1,3}[,.\s][0oO]{3}(?!\d)|\d{1,3}\.\d{3}(?!\d)|[\d0oO]+\.\d+|\d{1,3}(?:\.\d+)?|[lI|])\s*[,.'`"~]*\)?\s*$", &m) {
        n := ParseMultiplierNumber(m[1])
        if (n > 0)
            return n
    }
    return -1
}

; Extracts numeric value from OCR text like "Total Value: O 200" or "2.5K" or "1,250".
; When requireLabel is true, returns -1 unless "Total Value" / "Value" is actually present
; (prevents accidentally returning the last multiplier digit like "2" from "Perfect (x2)").
ParseCookieValue(text, requireLabel := false) {
    s := StrReplace(String(text), "`r", "`n")
    target := s
    if RegExMatch(s, "i)total\s*value[:\s]*(.*)$", &lm)
        target := lm[1]
    else if RegExMatch(s, "i)value[:\s]*(.*)$", &lm)
        target := lm[1]
    else if requireLabel
        return -1
    ; Take the last numeric token (skips coin icon misread as '0' or 'O' before the real number when separated)
    best := -1
    pos := 1
    while RegExMatch(target, "i)(\d[\d,]*(?:\.\d+)?)\s*([KMBT])?(?![A-Za-z])", &m, pos) {
        numStr := StrReplace(m[1], ",", "")
        if IsNumber(numStr) {
            n := Number(numStr)
            suf := StrUpper(m[2])
            if (suf = "K")
                n *= 1000
            else if (suf = "M")
                n *= 1000000
            else if (suf = "B")
                n *= 1000000000
            else if (suf = "T")
                n *= 1000000000000
            best := n
        }
        pos := m.Pos + m.Len
    }
    return best
}

FormatValue(v) {
    if (v >= 1000000000)
        return Format("{:.2f}B", v / 1000000000)
    if (v >= 1000000)
        return Format("{:.2f}M", v / 1000000)
    if (v >= 1000)
        return Format("{:.2f}K", v / 1000)
    return String(Round(v))
}

; Waits for a customer toast ("vip" or "dev").
; When maxWaitMs <= 0, waits indefinitely until stopped or target customer enters.
; When devOnly = true, ignores VIP Customers and only returns "dev".
WaitForCustomer(maxWaitMs, devOnly := false, valLabel := "", &skippedOut := 0, waitT0 := 0, &roleToastOut := "", &bakeryHwnd := 0) {
    global Stats
    roleToastOut := ""
    keepAliveIntervalMs := 600000
    staleGuardFallbackMs := 720000
    if (!bakeryHwnd || !WinExist("ahk_id " bakeryHwnd))
        bakeryHwnd := WinExist(Cfg.window)
    tEnd := maxWaitMs > 0 ? A_TickCount + maxWaitMs : 0
    boothT0 := A_TickCount
    lastJumpTick := A_TickCount
    lastSeenGuardKA := ScriptRunner.LastKeepAliveUtc()
    prevGuardActive := false
    drainMinMs := 800
    drainMaxMs := 3000
    clearQuietMs := 1000
    drainDone := false
    clearSince := 0
    lastDrainLog := 0
    lastVipSkipLog := 0
    while (tEnd = 0 || A_TickCount < tEnd) {
        CheckStopPauseFlags()
        if (!bakeryHwnd || !WinExist("ahk_id " bakeryHwnd))
            bakeryHwnd := WinExist(Cfg.window)
        guardActive := ScriptRunner.IsGuardActive()
        guardRunning := ScriptRunner.IsRunning("session_guard")
        if (guardActive && !prevGuardActive)
            LogLine("Session Guard sweep active — continuing covered-window watch for " (devOnly ? "Dev" : "VIP/Dev") " Customer.")
        else if (!guardActive && prevGuardActive)
            LogLine("Session Guard sweep finished — continuing " (devOnly ? "Dev" : "VIP/Dev") " wait.")
        prevGuardActive := guardActive

        kaUtc := ScriptRunner.LastKeepAliveUtc()
        if (kaUtc > lastSeenGuardKA) {
            lastSeenGuardKA := kaUtc
            lastJumpTick := A_TickCount
        }

        matchedTxt := ""
        role := DetectCustomerToastRole(&matchedTxt, bakeryHwnd, guardActive)
        if !drainDone {
            elapsedBooth := A_TickCount - boothT0
            if (role != "" && elapsedBooth < drainMaxMs) {
                clearSince := 0
                if (A_TickCount - lastDrainLog >= 3000) {
                    lastDrainLog := A_TickCount
                    LogLine("Ignoring early/queued " role " toast while draining at booth [" SubStr(matchedTxt, 1, 80) "]...")
                }
                Sleep 400
                continue
            }
            if (role = "") {
                if (clearSince = 0)
                    clearSince := A_TickCount
                if ((elapsedBooth >= drainMinMs && (A_TickCount - clearSince >= clearQuietMs)) || elapsedBooth >= drainMaxMs) {
                    drainDone := true
                    LogLine("Booth toast drain complete (" (elapsedBooth // 1000) "s) — watching for fresh " (devOnly ? "Dev" : "VIP/Dev") " Customer toast.")
                }
                Sleep 400
                continue
            }
            drainDone := true
            LogLine("Booth toast drain cap reached (" (elapsedBooth // 1000) "s) — arming customer detection.")
        }
        if (role = "dev") {
            if guardActive
                LogLine("Dev Customer spotted during Session Guard sweep — claiming priority immediately!")
            roleToastOut := matchedTxt
            return "dev"
        }
        if (role = "vip") {
            if !devOnly {
                if guardActive
                    LogLine("VIP Customer spotted during Session Guard sweep — claiming priority immediately!")
                roleToastOut := matchedTxt
                return "vip"
            }
            if (A_TickCount - lastVipSkipLog > 15000) {
                lastVipSkipLog := A_TickCount
                skippedOut += 1
                Stats.vipsSkipped += 1
                el := waitT0 > 0 ? FormatDurSec((A_TickCount - waitT0) // 1000) : "?"
                LogLine("VIP Customer ignored (#" skippedOut ") — holding cookie for a Dev Customer (" el " elapsed).")
                try Webhook.Event("BakeryVipSkip", "Bakery: VIP skipped (holding for Dev)", Format("Ignored VIP #{} while holding {} for a Dev Customer ({} elapsed, {} total VIPs skipped).", skippedOut, valLabel != "" ? valLabel : "Dev cookie", el, Stats.vipsSkipped), 0x71717A, false, 60)
            }
        }

        sinceJumpMs := A_TickCount - lastJumpTick
        if (!guardActive && ((!guardRunning && sinceJumpMs >= keepAliveIntervalMs) || (guardRunning && sinceJumpMs >= staleGuardFallbackMs))) {
            jumpTxt := ""
            jumpRole := DoSelfKeepAliveJump(&bakeryHwnd, devOnly, guardRunning, &jumpTxt)
            lastJumpTick := A_TickCount
            if (jumpRole = "dev" || (jumpRole = "vip" && !devOnly)) {
                roleToastOut := jumpTxt
                return jumpRole
            }
        }
        Sleep 350
    }
    return ""
}

DoSelfKeepAliveJump(&hwnd, devOnly, guardRunning, &roleToastOut := "") {
    roleToastOut := ""
    if (!hwnd || !WinExist("ahk_id " hwnd))
        hwnd := WinExist(Cfg.window)
    if !hwnd
        return ""
    preTxt := ""
    preRole := DetectCustomerToastRole(&preTxt, hwnd, false)
    if (preRole = "dev" || (preRole = "vip" && !devOnly)) {
        roleToastOut := preTxt
        return preRole
    }
    prevActive := 0
    try prevActive := WinActive("A")
    focused := false
    try {
        if (WinGetMinMax("ahk_id " hwnd) = -1)
            WinRestore "ahk_id " hwnd
        WinActivate "ahk_id " hwnd
        focused := WinWaitActive("ahk_id " hwnd, , 1.5)
    }
    if !focused {
        LogLine("WARNING: Could not focus Bakery window for anti-AFK jump — retrying next cycle.")
        return ""
    }
    Sleep 100
    postTxt := ""
    postRole := DetectCustomerToastRole(&postTxt, hwnd, false)
    if (postRole = "dev" || (postRole = "vip" && !devOnly)) {
        roleToastOut := postTxt
        return postRole
    }
    try {
        SendEvent "{Space down}"
        Sleep 60
    } finally {
        SendEvent "{Space up}"
    }
    Sleep 120
    if (prevActive && prevActive != hwnd && WinExist("ahk_id " prevActive))
        try WinActivate "ahk_id " prevActive
    LogLine(guardRunning ? "Anti-AFK jump sent (Session Guard running but no sweep in 12m; next in 10m)." : "Anti-AFK jump sent (Session Guard inactive; next in 10m).")
    return ""
}

DetectCustomerToastRole(&matchedTxt := "", targetHwnd := 0, forcePrint := false) {
    static lastTraceTick := 0
    matchedTxt := ""
    hwnd := (targetHwnd && WinExist("ahk_id " targetHwnd)) ? targetHwnd : WinExist(Cfg.window)
    if !hwnd
        return ""
    ownedHbm := 0
    try {
        if (WinGetMinMax("ahk_id " hwnd) = -1)
            return ""
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
        rx := Round(cx + cw * 0.24), ry := Round(cy + ch * 0.74)
        rw := Round(cw * 0.52), rh := Round(ch * 0.12)
        if (rw < 8 || rh < 8)
            return ""
        hbmPtr := 0
        screenCap := 0
        isForeground := (WinActive("A") = hwnd)
        if (forcePrint || !isForeground) {
            ownedHbm := CaptureWindowRectHbm(hwnd, rx, ry, rw, rh)
            hbmPtr := ownedHbm
            if (!hbmPtr && isForeground) {
                screenCap := OCR.CreateHBitmap(rx, ry, rw, rh, 0, 1)
                hbmPtr := screenCap.ptr
            }
        } else {
            screenCap := OCR.CreateHBitmap(rx, ry, rw, rh, 0, 1)
            hbmPtr := screenCap.ptr
        }
        if !hbmPtr
            return ""
        res := OcrRectResultFromHbm(hbmPtr, rw, rh, 2.5, 16)
        toast := IsObject(res) ? res.obj.Text : ""
        flat := Trim(RegExReplace(toast, "[\r\n]+", " | "))
        role := ClassifyCustomerToast(toast)
        if (role = "dev") {
            acc := CountToastAccentColorsFromHbm(hbmPtr, rw, rh)
            if (acc.purple >= 12 && acc.yellow < 10) {
                matchedTxt := flat " [p=" acc.purple "]"
                return "dev"
            }
            devTxt := ""
            if ConfirmDevCustomerToastFromHbm(hbmPtr, rw, rh, &devTxt, 3.0) {
                matchedTxt := devTxt
                return "dev"
            }
            LogLine("Ignored unconfirmed dev toast [" flat "] (p=" acc.purple " y=" acc.yellow " confirm=[" devTxt "]).")
            if (ClassifyCustomerToast(devTxt, true) = "vip") {
                matchedTxt := devTxt
                return "vip"
            }
            if (ClassifyCustomerToast(toast, true) = "vip") {
                matchedTxt := flat
                return "vip"
            }
            return ""
        }
        if (role = "vip") {
            matchedTxt := flat
            return "vip"
        }
        hasEntered := RegExMatch(toast, "i)ha[s5]\s*[e3]nt[e3]r[e3]d\s*y[o0][uv]r|ent[e3]r[e3]d\s*y[o0][uv]r\s*(?:[bd]aker)") > 0
        if hasEntered {
            acc := CountToastAccentColorsFromHbm(hbmPtr, rw, rh)
            if (acc.purple >= 15 && acc.yellow < 10) {
                matchedTxt := flat " [purple-entered p=" acc.purple " y=" acc.yellow "]"
                return "dev"
            }
        }
        if RegExMatch(toast, "i)(?:customer|cust[o0](?:m|rn)[e3]r|[bd]aker[yv]|entere?d?|approach|arriv)") {
            devTxt := ""
            if ConfirmDevCustomerToastFromHbm(hbmPtr, rw, rh, &devTxt, 3.0) {
                matchedTxt := devTxt
                return "dev"
            }
            if (ClassifyCustomerToast(devTxt, true) = "vip") {
                matchedTxt := devTxt
                return "vip"
            }
            if (Cfg.trace && A_TickCount - lastTraceTick >= 5000) {
                lastTraceTick := A_TickCount
                acc := CountToastAccentColorsFromHbm(hbmPtr, rw, rh)
                LogLine("TRACE Toast unmatched [" flat "] (3x=[" devTxt "] p=" acc.purple " y=" acc.yellow ")")
            }
        }
    } finally {
        if ownedHbm
            DllCall("gdi32\DeleteObject", "ptr", ownedHbm)
    }
    return ""
}

CountToastAccentColorsFromHbm(hbmPtr, rw, rh) {
    if (!hbmPtr || rw <= 0 || rh <= 0 || !EnsureGdip())
        return {purple: 0, yellow: 0}
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbmPtr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return {purple: 0, yellow: 0}
    purple := 0, yellow := 0
    try {
        y := 0
        while (y < rh) {
            x := 0
            while (x < rw) {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", y, "uint*", &argb) = 0) {
                    r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                    if (b >= 170 && r >= 100 && g <= 125 && (b - g) >= 75 && (r - g) >= 35)
                        purple += 1
                    else if (r >= 210 && g >= 170 && b <= 100 && (r - b) >= 120 && (g - b) >= 80)
                        yellow += 1
                }
                x += 2
            }
            y += 2
        }
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
    return {purple: purple, yellow: yellow}
}

ConfirmDevCustomerToastFromHbm(hbmPtr, rw, rh, &outTxt := "", scale := 3.0) {
    outTxt := ""
    res := OcrRectResultFromHbm(hbmPtr, rw, rh, scale, 20)
    if !IsObject(res)
        return false
    outTxt := Trim(RegExReplace(res.obj.Text, "[\r\n]+", " | "))
    if (ClassifyCustomerToast(res.obj.Text) != "dev")
        return false
    for w in res.obj.Words {
        cleaned := Trim(RegExReplace(w.Text, "^[^A-Za-z0-9]+|[^A-Za-z0-9]+$", ""))
        if !RegExMatch(cleaned, "i)^[d0][e3c]v$")
            continue
        br := w.BoundingRect
        lx := Max(0, Round((br.x - res.pad) / res.sc) - 2)
        ly := Max(0, Round((br.y - res.pad) / res.sc) - 2)
        ww := Max(4, Min(rw - lx, Round(br.w / res.sc) + 4))
        wh := Max(4, Min(rh - ly, Round(br.h / res.sc) + 4))
        if RectHasYellowTextFromHbm(hbmPtr, lx, ly, ww, wh)
            return false
    }
    return true
}

RectHasYellowTextFromHbm(hbmPtr, ox, oy, rw, rh) {
    if (!hbmPtr || rw <= 0 || rh <= 0 || !EnsureGdip())
        return false
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbmPtr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return false
    yellow := 0, tot := 0
    try {
        y := 0
        while (y < rh) {
            x := 0
            while (x < rw) {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", ox + x, "int", oy + y, "uint*", &argb) = 0) {
                    r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                    if (r >= 210 && g >= 170 && b <= 100 && (r - b) >= 120 && (g - b) >= 80)
                        yellow += 1
                    tot += 1
                }
                x += 2
            }
            y += 2
        }
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
    return yellow >= 4 && tot > 0 && (yellow / tot) >= 0.15
}

ClassifyCustomerToast(txt, skipDev := false) {
    s := RegExReplace(String(txt), "[\r\n]+", " ")
    hasCtx := RegExMatch(s, "i)(?:customer|cust[o0](?:m|rn)[e3]r|[bd]aker[yv]|entere?d?|approach|arriv)") > 0
    if !hasCtx
        return ""
    if (!skipDev && RegExMatch(s, "i)\b[d0][e3c]v\s*c[uv]st[o0](?:m|rn)[e3]r\b"))
        return "dev"
    if RegExMatch(s, "i)v[i1l|!I]p")
        return "vip"
    return ""
}

; Checks the value of a leftover cookie held at Dough BEFORE touching the Sell Shelf.
; Returns: 1 = handled/cleared (reset loop), 2 = raw dough only (continue straight to Cutter), 0 = safety stop.
HandleLeftoverCookieAtDough() {
    global Stats
    val := ReadCookieValue()
    if (val < 0) {
        SleepCheck(300)
        val := ReadCookieValue()
    }
    if (val < 0 && IsRawDoughOnly()) {
        LogLine("SAFETY: Holding raw dough only (no shape/bake yet) — continuing straight to Cookie Cutter.")
        try Webhook.Event("BakeryOcrNote", "Bakery: Resumed raw dough", "Found uncut/unbaked dough in hand at Dough — continuing straight to Cookie Cutter instead of stopping.", 0x3498DB, false, 30)
        return 2
    }
    Stats.lastValue := val
    WriteState()
    LogLine("SAFETY: Already holding a cookie at Dough — value: " (val >= 0 ? FormatValue(val) : "unreadable") " (VIP: " FormatValue(Cfg.minVipValue) ", Dev: " FormatValue(Cfg.minDevValue) ").")

    if (Cfg.waitForDev && val >= 0 && val >= Cfg.minDevValue) {
        LogLine("SAFETY: Preserving Dev-tier leftover cookie (" FormatValue(val) ") — walking to Decor then Helpers/Counter...")
        try Webhook.Event("BakerySafety", "Bakery: Saved Dev-tier leftover cookie", "Found " FormatValue(val) " cookie already in hand at Dough — routing to Dev wait instead of Sell Shelf.", 0x9B59B6, true, 15)
        HoldWalkMs(Cfg.backKey, 150)
        HoldWalkMs(Cfg.rightKey, Max(100, Cfg.cutterStepMs + Cfg.ovenStepMs + Cfg.decorStepMs))
        HoldWalkMs(Cfg.forwardKey, 150)
        SleepCheck(150)
        HandleHighValueCookie(val, true, true)
        return 1
    }
    if (Cfg.waitForVip && val >= 0 && val >= Cfg.minVipValue) {
        LogLine("SAFETY: Preserving VIP-tier leftover cookie (" FormatValue(val) ") — walking to Decor then Helpers/Counter...")
        try Webhook.Event("BakerySafety", "Bakery: Saved VIP-tier leftover cookie", "Found " FormatValue(val) " cookie already in hand at Dough — routing to VIP/Dev wait instead of Sell Shelf.", 0xFAA61A, true, 15)
        HoldWalkMs(Cfg.backKey, 150)
        HoldWalkMs(Cfg.rightKey, Max(100, Cfg.cutterStepMs + Cfg.ovenStepMs + Cfg.decorStepMs))
        HoldWalkMs(Cfg.forwardKey, 150)
        SleepCheck(150)
        HandleHighValueCookie(val, false, true)
        return 1
    }
    if (val < 0) {
        CaptureFrame("leftover_unreadable")
        FlushFrames()
        if (Cfg.waitForVip || Cfg.waitForDev) {
            LogLine("SAFETY: Unreadable leftover cookie at Dough — routing to VIP/Dev safety hold instead of dumping on Sell Shelf.")
            try Webhook.Event("BakerySafety", "Bakery: Unreadable leftover safety hold", "Could not read leftover cookie at Dough — routing to VIP/Dev wait instead of dumping on Sell Shelf.", 0xFAA61A, true, 30)
            HoldWalkMs(Cfg.backKey, 150)
            HoldWalkMs(Cfg.rightKey, Max(100, Cfg.cutterStepMs + Cfg.ovenStepMs + Cfg.decorStepMs))
            HoldWalkMs(Cfg.forwardKey, 150)
            SleepCheck(150)
            HandleHighValueCookie(-1, false, true)
            return 1
        }
        Stats.phase := "error"
        WriteState()
        LogLine("ERROR: SAFETY STOP — holding a leftover cookie at Dough whose value is unreadable. Refusing to deposit it to Sell Shelf!")
        try Webhook.Event("Error", "Bakery: Safety stop (unreadable leftover cookie)", "Holding a cookie at Dough whose value could not be read. Stopped instead of throwing it on the Sell Shelf.", 0xED4245, true, 0, true)
        try Webhook.Flush(2500)
        return 0
    }

    LogLine("Leftover cookie (" FormatValue(val) ") is below hold threshold — clearing to Sell Shelf...")
    ClearLeftoverCookieFromDough()
    return 1
}

; Confirms the Current Cookie card holds ONLY raw dough (1 multiplier, empty shape/bake lines).
IsRawDoughOnly() {
    hwnd := WinExist(Cfg.window)
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        lx := Round(cx + cw * 0.742), lw := Round(cw * 0.122)
        linesTxt := Trim(RegExReplace(OcrRectPadded(lx, Round(cy + ch * 0.158), lw, Round(ch * 0.105), 2.5, 24), "[\r\n]+", " "))
        l1Txt := Trim(RegExReplace(OcrRectPadded(lx, Round(cy + ch * 0.158), lw, Round(ch * 0.036), 5.0, 24), "[\r\n]+", " "))
        l2Txt := Trim(RegExReplace(OcrRectPadded(lx, Round(cy + ch * 0.191), lw, Round(ch * 0.037), 5.0, 24), "[\r\n]+", " "))
        l3Txt := Trim(RegExReplace(OcrRectPadded(lx, Round(cy + ch * 0.224), lw, Round(ch * 0.037), 5.0, 24), "[\r\n]+", " "))
        return IsRawDoughOnlyText(linesTxt, l1Txt, l2Txt, l3Txt)
    }
    return false
}

IsRawDoughOnlyText(linesTxt, l1Txt, l2Txt, l3Txt) {
    if (ParseSingleLineMultiplier(l1Txt) <= 0)
        return false
    if (StrLen(RegExReplace(String(l2Txt), "[^A-Za-z0-9]", "")) > 1)
        return false
    if (StrLen(RegExReplace(String(l3Txt), "[^A-Za-z0-9]", "")) > 1)
        return false
    m := ParseCookieMultipliers(linesTxt)
    if (m.cnt != 1)
        return false
    combined := String(linesTxt) " " String(l1Txt) " " String(l2Txt) " " String(l3Txt)
    if IsGingerbreadHouseText(combined)
        return false
    if RegExMatch(combined, "i)(?:p[e3]rf[e3]c|bak[e3]d|b[uv]rnt|total\s*value)")
        return false
    return true
}

; Clears a confirmed low-value stranded cookie when Dough refuses input (e.g. script restarted mid-cookie).
; Tries Sell Shelf directly first (if already decorated), otherwise decorates then deposits.
ClearLeftoverCookieFromDough() {
    totalRight := Max(100, Cfg.cutterStepMs + Cfg.ovenStepMs + Cfg.decorStepMs + Cfg.shelfStepMs)
    HoldWalkMs(Cfg.backKey, 150)
    HoldWalkMs(Cfg.rightKey, totalRight)
    HoldWalkMs(Cfg.forwardKey, 150)
    SleepCheck(150)
    TapKey(Cfg.interactKey)
    SleepCheck(Cfg.afterShelfMs)
    if !IsCurrentCookieVisible() {
        LogLine("Recovered: deposited leftover cookie on Sell Shelf.")
        return true
    }
    ; Cookie may be baked but not yet decorated — step left to Decor, decorate, then deposit
    HoldWalkMs(Cfg.leftKey, Cfg.shelfStepMs)
    SleepCheck(150)
    TapKey(Cfg.interactKey)
    WaitDecoratingDone()
    TapKey(Cfg.interactKey)
    SleepCheck(250)
    HoldWalkMs(Cfg.rightKey, Cfg.shelfStepMs)
    SleepCheck(150)
    TapKey(Cfg.interactKey)
    SleepCheck(Cfg.afterShelfMs)
    if !IsCurrentCookieVisible() {
        LogLine("Recovered: decorated and deposited leftover cookie.")
        return true
    }
    LogLine("WARNING: Could not clear leftover cookie automatically — check Roblox.")
    return false
}

; Confirms each station's bottom toast (same region as VIP/Dev: x=0.24..0.76, y=0.74..0.86).
; If an unrelated event toast temporarily covers it (VIP/Dev/Customer bought/Axe), lets it pass;
; if the toast is missing after retries, returns false so the loop teleport-resets.
VerifyStationToast(stage, pattern, maxTries := 3, warnOnMiss := true) {
    hwnd := WinExist(Cfg.window)
    if !hwnd
        return false
    lastTxt := ""
    Loop maxTries {
        try {
            WinGetClientPos &cx, &cy, &cw, &ch, hwnd
            txt := OcrRectPadded(Round(cx + cw * 0.24), Round(cy + ch * 0.74), Round(cw * 0.52), Round(ch * 0.12), 2.0, 16)
            lastTxt := RegExReplace(txt, "[\r\n]+", " | ")
            if RegExMatch(txt, pattern)
                return true
            if RegExMatch(txt, "i)(?:v[i1l|!I]p|\bd[e3]v\b|customer|bought|shelf|entered|equipped)") {
                if Cfg.trace
                    LogLine("TRACE Toast " stage " covered by [" lastTxt "]")
                return true
            }
        }
        if (A_Index < maxTries)
            SleepCheck(180)
    }
    if warnOnMiss
        LogLine("FAILSAFE: Missed " stage " toast ([" lastTxt "]) — teleport-resetting now.")
    return false
}

IsCurrentCookieVisible() {
    hwnd := WinExist(Cfg.window)
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        txt := OcrRectPadded(Round(cx + cw * 0.685), Round(cy + ch * 0.115), Round(cw * 0.180), Round(ch * 0.060), 2.0, 16)
        return RegExMatch(txt, "i)(?:current|cook[il1]e)") > 0
    }
    return false
}

CheckCookieSold(&payout := "") {
    hwnd := WinExist(Cfg.window)
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        toast := OCR.FromRect(Round(cx + cw * 0.25), Round(cy + ch * 0.68), Round(cw * 0.50), Round(ch * 0.16), {scale: 2}).Text
        if RegExMatch(toast, "i)(\+?\s*[\d.,]+\s*[KMBTQaQiSxSpOcNo]*)\s*gingerbread\s*coins", &pm) {
            payout := Trim(RegExReplace(pm[1], "\s+", "")) " Gingerbread Coins"
            return true
        }
        if RegExMatch(toast, "i)gingerbread\s*coins")
            return true
        return !IsCurrentCookieVisible()
    }
    return false
}

FormatDurSec(sec) {
    s := Max(0, Round(sec))
    h := s // 3600
    m := Mod(s, 3600) // 60
    r := Mod(s, 60)
    if (h > 0)
        return Format("{}h {}m {}s", h, m, r)
    if (m > 0)
        return Format("{}m {}s", m, r)
    return r "s"
}

; ---------------------------------------------------- axe equip (OCR check) --
; Mirrors PresentDelivery.ahk EquipAxe() using the shared [keybinds] AxeKey.

StripKeyMods(spec) {
    s := Trim(String(spec))
    while (s != "") {
        ch := SubStr(s, 1, 1)
        if (ch = "^" || ch = "!" || ch = "+" || ch = "$" || ch = "*" || ch = "~")
            s := SubStr(s, 2)
        else
            break
    }
    return s
}

AxeToastState(text) {
    if (text = "")
        return ""
    if RegExMatch(text, "i)(?:^|[\s\-_'.,!])(?:[uvl1i]n|n)[\s\-_']*e?qu?[il1]p")
        return "unequipped"
    if RegExMatch(text, "i)\bequ?[il1]pp?ed\b.{0,40}\bax[eoc3]?\b")
        return "equipped"
    return ""
}

ReadAxeToast() {
    hwnd := WinExist(Cfg.window)
    if !hwnd
        return ""
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
        scale := Min(3.0, Max(2.0, 2.0 * 1080 / ch))
        return OcrRectPadded(Round(cx + cw * 0.15), Round(cy + ch * 0.77), Round(cw * 0.70), Round(ch * 0.12), scale, 16)
    }
    return ""
}

ReadAxeToastWhite() {
    hwnd := WinExist(Cfg.window)
    if !hwnd || !EnsureGdip()
        return ""
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
    } catch {
        return ""
    }
    rx0 := Round(cx + cw * 0.15), ry0 := Round(cy + ch * 0.77)
    w := Round(cw * 0.70), h := Round(ch * 0.12)
    scale := Min(3.0, Max(2.0, 2.0 * 1080 / ch))
    hbm := OCR.CreateHBitmap(rx0, ry0, w, h, 0, 1)
    pSrc := 0, pDst := 0, pGfx := 0, locked := false
    bmd := Buffer(32, 0), rect := Buffer(16, 0)
    NumPut("int", 0, "int", 0, "int", w, "int", h, rect)
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pSrc) || !pSrc)
        return ""
    try {
        if DllCall("gdiplus\GdipBitmapLockBits", "ptr", pSrc, "ptr", rect, "uint", 3, "int", 0x26200A, "ptr", bmd)
            return ""
        locked := true
        stride := NumGet(bmd, 8, "int")
        scan0 := NumGet(bmd, 16, "ptr")
        loop h {
            row := scan0 + (A_Index - 1) * stride
            loop w {
                off := row + (A_Index - 1) * 4
                bC := NumGet(off, 0, "uchar"), gC := NumGet(off, 1, "uchar"), rC := NumGet(off, 2, "uchar")
                mx := Max(rC, Max(gC, bC)), mn := Min(rC, Min(gC, bC))
                isWhite := (mn >= 200 && (mx - mn) <= 35)
                NumPut("uint", isWhite ? 0xFF000000 : 0xFFFFFFFF, off)
            }
        }
        DllCall("gdiplus\GdipBitmapUnlockBits", "ptr", pSrc, "ptr", bmd), locked := false
        sW := Ceil(w * scale), sH := Ceil(h * scale), pad := 16
        if (DllCall("gdiplus\GdipCreateBitmapFromScan0", "int", sW + pad * 2, "int", sH + pad * 2, "int", 0, "int", 0x26200A, "ptr", 0, "ptr*", &pDst) || !pDst)
            return ""
        if (DllCall("gdiplus\GdipGetImageGraphicsContext", "ptr", pDst, "ptr*", &pGfx) || !pGfx)
            return ""
        DllCall("gdiplus\GdipSetInterpolationMode", "ptr", pGfx, "int", 7)
        DllCall("gdiplus\GdipGraphicsClear", "ptr", pGfx, "uint", 0xFFFFFFFF)
        DllCall("gdiplus\GdipDrawImageRectRectI", "ptr", pGfx, "ptr", pSrc, "int", pad, "int", pad, "int", sW, "int", sH, "int", 0, "int", 0, "int", w, "int", h, "int", 2, "ptr", 0, "ptr", 0, "ptr", 0)
        DllCall("gdiplus\GdipDeleteGraphics", "ptr", pGfx), pGfx := 0
        return OCR.FromBitmap(pDst, {scale: 1}).Text
    } finally {
        if locked
            DllCall("gdiplus\GdipBitmapUnlockBits", "ptr", pSrc, "ptr", bmd)
        if pGfx
            DllCall("gdiplus\GdipDeleteGraphics", "ptr", pGfx)
        if pDst
            DllCall("gdiplus\GdipDisposeImage", "ptr", pDst)
        if pSrc
            DllCall("gdiplus\GdipDisposeImage", "ptr", pSrc)
    }
}

PollAxeToast(&lastText) {
    raw := ReadAxeToast()
    if (raw != "")
        lastText := raw
    s1 := AxeToastState(raw)
    if (s1 = "unequipped" || s1 = "equipped")
        return s1
    masked := ReadAxeToastWhite()
    if (masked != "")
        lastText := masked
    s2 := AxeToastState(masked)
    if (s2 = "unequipped" || s2 = "equipped")
        return s2
    return ""
}

EquipAxe() {
    global AxeEquipped
    axeKey := StripKeyMods(Cfg.axeKey)
    if (axeKey = "")
        axeKey := "1"
    LogLine("Equipping axe (key " StrUpper(axeKey) ")...")
    lastText := ""
    sawUnequipped := false
    presses := 0
    maxPresses := 2
    while (presses < maxPresses) {
        CheckFlags()
        TapKey(axeKey)
        presses += 1
        SleepCheck((sawUnequipped && presses > 1) ? 300 : 120)
        state := ""
        Loop 3 {
            CheckFlags()
            res := PollAxeToast(&lastText)
            if (res != "") {
                state := res
                break
            }
            SleepCheck(80)
        }
        if (state = "equipped") {
            AxeEquipped := true
            LogLine("Axe equipped confirmed.")
            return true
        }
        if (state = "unequipped") {
            if Cfg.trace
                LogLine("TRACE EquipAxe saw unequipped (press=" presses ") [" RegExReplace(lastText, "[\r\n]+", " | ") "] - pressing " StrUpper(axeKey) " again")
            sawUnequipped := true
            if (presses = maxPresses && maxPresses < 3)
                maxPresses := 3
            SleepCheck(60)
            continue
        }
        SleepCheck(60)
    }
    if Cfg.trace
        LogLine("TRACE EquipAxe miss presses=" presses " sawUnequipped=" (sawUnequipped ? 1 : 0) " last=[" RegExReplace(lastText, "[\r\n]+", " | ") "]")
    if sawUnequipped
        LogLine("WARNING: Axe toggled back on after unequip, but OCR could not confirm the second toast.")
    else
        LogLine("WARNING: Could not confirm axe equipped via OCR — continuing.")
    return false
}

SampleRegionColors(fx, fy, fw, fh) {
    hwnd := WinExist(Cfg.window)
    if !hwnd
        return 0
    try {
        if (WinGetMinMax(hwnd) = -1)
            return 0
        WinGetClientPos &cx, &cy, &cw, &ch, hwnd
    } catch {
        return 0
    }
    if (cw < 200 || ch < 150 || !EnsureGdip())
        return 0
    x0 := Round(cx + cw * fx), y0 := Round(cy + ch * fy)
    w := Max(2, Round(cw * fw)), h := Max(2, Round(ch * fh))
    hbm := OCR.CreateHBitmap(x0, y0, w, h, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return 0
    green := 0, red := 0, minGX := w, maxGX := -1
    try {
        y := 0
        while (y < h) {
            x := 0
            while (x < w) {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", y, "uint*", &argb) = 0) {
                    r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                    if (g >= 180 && (g - r) >= 40 && (g - b) >= 50) {
                        green += 1
                        if (x < minGX)
                            minGX := x
                        if (x > maxGX)
                            maxGX := x
                    }
                    if (r >= 170 && (r - g) >= 60 && (r - b) >= 60)
                        red += 1
                }
                x += 2
            }
            y += 2
        }
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
    spanW := (green > 0 && maxGX >= minGX) ? (maxGX - minGX) / cw : 0
    return {green: green, red: red, spanW: spanW}
}

; ------------------------------------------------------- input & helpers --

ForceWindowSize(targetW := 800, targetH := 600) {
    hwnd := WinExist(Cfg.window)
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

EnsureRobloxFocus(preferredHwnd := 0) {
    hwnd := (preferredHwnd && WinExist("ahk_id " preferredHwnd)) ? preferredHwnd : WinExist(Cfg.window)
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

; Matches PresentDelivery.ahk ClickAt() — includes the small relative wiggle so Roblox UI
; registers hover before the click lands.
ClickClientFrac(fx, fy) {
    hwnd := WinExist(Cfg.window)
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

TapKey(key) {
    CheckFlags()
    SendEvent "{" key " down}"
    Sleep 55
    SendEvent "{" key " up}"
}

; Scales movement hold durations using PresentDelivery's calibrated [walk] Speed.
HoldWalkMs(key, ms) {
    if (ms <= 0)
        return
    HoldKeyMs(key, Max(1, Round(ms * Cfg.walkScale)))
}

HoldKeyMs(key, ms) {
    static qpf := 0
    if (ms <= 0)
        return
    if !qpf
        DllCall("QueryPerformanceFrequency", "int64*", &qpf)
    CheckFlags()
    Held[key] := true
    DllCall("QueryPerformanceCounter", "int64*", &tNow := 0)
    tEnd := tNow + Round(ms * qpf / 1000.0)
    SendEvent "{" key " down}"
    try {
        loop {
            DllCall("QueryPerformanceCounter", "int64*", &tNow)
            remMs := (tEnd - tNow) * 1000.0 / qpf
            if (remMs <= 0)
                break
            if (remMs > 20) {
                CheckFlags()
                Sleep 1
            } else if (remMs > 4) {
                Sleep 1
            } else {
                Sleep 0
            }
        }
    } finally {
        SendEvent "{" key " up}"
        if Held.Has(key)
            Held.Delete(key)
    }
}

ReleaseAllKeys() {
    keys := []
    for k in Held
        keys.Push(k)
    for k in keys {
        try SendEvent "{" k " up}"
        Held.Delete(k)
    }
}

SleepCheck(ms) {
    tEnd := A_TickCount + ms
    while (A_TickCount < tEnd) {
        CheckFlags()
        Sleep 40
    }
}

CheckStopPauseFlags() {
    if FileExist(StopFlag)
        throw BakeryStop("stop")
    if FileExist(PauseFlag) {
        ReleaseAllKeys()
        wasPassive := (Stats.phase = "waiting_vip" || Stats.phase = "waiting_dev")
        ScriptRunner.SetScriptBusy("bakery", false, 0)
        oldPhase := Stats.phase
        Stats.phase := "paused"
        WriteState()
        while (FileExist(PauseFlag) && !FileExist(StopFlag))
            Sleep 100
        if FileExist(StopFlag)
            throw BakeryStop("stop")
        if !wasPassive {
            ScriptRunner.WaitForGuard(30000, () => FileExist(StopFlag) != "")
            ScriptRunner.SetScriptBusy("bakery", true, 0)
        }
        Stats.phase := oldPhase
        WriteState()
    }
}

CheckFlags() {
    CheckStopPauseFlags()
}

; ------------------------------------------------------- config & logging --

LoadBakerySettings() {
    path := IniPath()
    EnsureDir(APP_ROOT "\lib\config")
    defs := [
        ["window",            "Window",            "ahk_exe RobloxPlayerBeta.exe"],
        ["windowW",           "WindowW",           1024],
        ["windowH",           "WindowH",           768],
        ["tpKey",             "TpKey",             "t"],
        ["interactKey",       "InteractKey",       "e"],
        ["forwardKey",        "ForwardKey",        "w"],
        ["backKey",           "BackKey",           "s"],
        ["leftKey",           "LeftKey",           "a"],
        ["rightKey",          "RightKey",          "d"],
        ["turnKey",           "TurnKey",           "Right"],
        ["coinBtnX",          "CoinBtnX",          0.6625],
        ["coinBtnY",          "CoinBtnY",          0.4309],
        ["coinBtnSaved",      "CoinBtnSaved",      0],
        ["zoomNotches",       "ZoomNotches",       8],
        ["trace",             "Trace",             0],
        ["tpLoadMs",          "TpLoadMs",          2200],
        ["minVipValue",           "MinVipValue",           100],
        ["waitForVip",            "WaitForVip",            1],
        ["minDevValue",           "MinDevValue",           50000],
        ["waitForDev",            "WaitForDev",            0],
        ["devWaitMaxSec",         "DevWaitMaxSec",         0],
        ["devTimeoutFallbackVip", "DevTimeoutFallbackVip", 0],
        ["sellUnreadable",        "SellUnreadable",        0],
        ["autoDisableSeller",     "AutoDisableSeller",     1],
        ["vipWaitMaxSec",         "VipWaitMaxSec",         600],
        ["resetByTeleport",   "ResetByTeleport",   1],
        ["resetEveryLoops",   "ResetEveryLoops",   4],
        ["doughForwardMs",    "DoughForwardMs",    890],
        ["doughLeftMs",       "DoughLeftMs",       740],
        ["afterDoughMs",      "AfterDoughMs",      600],
        ["cutterStepMs",      "CutterStepMs",      320],
        ["cutterForwardMs",   "CutterForwardMs",   145],
        ["cutterWaitMs",      "CutterWaitMs",      2200],
        ["ovenBackMs",        "OvenBackMs",        185],
        ["ovenStepMs",        "OvenStepMs",        445],
        ["ovenForwardMs",     "OvenForwardMs",     165],
        ["ovenTimeoutMs",     "OvenTimeoutMs",     12000],
        ["afterOvenMs",       "AfterOvenMs",       650],
        ["decorBackMs",       "DecorBackMs",       190],
        ["decorStepMs",       "DecorStepMs",       340],
        ["decorForwardMs",    "DecorForwardMs",    210],
        ["decorWaitMs",       "DecorWaitMs",       3600],
        ["shelfStepMs",       "ShelfStepMs",       200],
        ["shelfForwardMs",    "ShelfForwardMs",    0],
        ["afterShelfMs",      "AfterShelfMs",      650],
        ["walkBackPadMs",     "WalkBackPadMs",     0],
        ["baseSpeed",         "BaseSpeed",         55.6],
        ["equipAxe",          "EquipAxe",          1],
        ["turn180Ms",         "Turn180Ms",         1500],
        ["toHelpersMs",       "ToHelpersMs",       900],
        ["toHelpersBackMs",       "ToHelpersBackMs",       980],
        ["toHelpersRightMs",      "ToHelpersRightMs",      980],
        ["benchToCounterLeftMs",  "BenchToCounterLeftMs",  260],
        ["benchToCounterMs",      "BenchToCounterMs",      420],
        ["benchToCounterRightMs", "BenchToCounterRightMs", 160],
        ["alignEnabled",      "AlignEnabled",      1],
        ["alignDoughX",       "AlignDoughX",       0.312],
        ["alignDoughY",       "AlignDoughY",       0.382],
        ["alignCutterX",      "AlignCutterX",      0.387],
        ["alignCutterY",      "AlignCutterY",      0.499],
        ["alignOvenX",        "AlignOvenX",        0.446],
        ["alignOvenY",        "AlignOvenY",        0.421],
        ["alignDecorX",       "AlignDecorX",       0.490],
        ["alignDecorY",       "AlignDecorY",       0.353]
    ]
    c := {}
    for d in defs {
        val := IniRead(path, "bakery", d[2], "`n")
        if (val = "`n") {
            val := d[3]
            IniWrite val, path, "bakery", d[2]
        }
        c.%d[1]% := IsNumber(val) ? Number(val) : val
    }
    rawSpd := IniRead(path, "walk", "Speed", "")
    c.walkSpeed := (IsNumber(rawSpd) && Number(rawSpd) > 0) ? Number(rawSpd) : c.baseSpeed
    c.walkScale := (c.baseSpeed > 0 && c.walkSpeed > 0) ? Min(3.0, Max(0.25, c.baseSpeed / c.walkSpeed)) : 1.0
    rawAxe := Trim(IniRead(path, "keybinds", "AxeKey", "1"))
    c.axeKey := (rawAxe != "") ? rawAxe : "1"
    return c
}

WriteState() {
    EnsureDir(ScriptRunner.IpcDir)
    try {
        IniWrite 1, StatePath, "status", "Running"
        IniWrite ProcessExist(), StatePath, "status", "Pid"
        IniWrite Stats.phase, StatePath, "status", "Phase"
        IniWrite Stats.loops, StatePath, "stats", "Loops"
        IniWrite Stats.cookiesMade, StatePath, "stats", "CookiesMade"
        IniWrite Stats.cookiesSold, StatePath, "stats", "CookiesSold"
        IniWrite Stats.vipSold, StatePath, "stats", "VipSold"
        IniWrite Stats.devSold, StatePath, "stats", "DevSold"
        IniWrite Stats.lastValue, StatePath, "stats", "LastValue"
    }
}

OnBakeryExit(*) {
    ReleaseAllKeys()
    ScriptRunner.ClearScriptState("bakery")
    try {
        IniWrite 0, StatePath, "status", "Running"
        IniWrite "stopped", StatePath, "status", "Phase"
        if FileExist(StopFlag)
            FileDelete StopFlag
        if FileExist(PauseFlag)
            FileDelete PauseFlag
    }
    LogLine("Bakery monitor stopped.")
}

ResolveParent(dir, levels) {
    p := RTrim(dir, "\")
    Loop levels
        SplitPath p, , &p
    return p
}

BakeryFramesDir() => APP_ROOT "\lib\logs\debug_frames\bakery"

CaptureFrame(label) {
    global Frames
    if !Cfg.trace
        return
    try {
        hwnd := WinExist(Cfg.window)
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
    dir := BakeryFramesDir()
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
LogPath() => APP_ROOT "\lib\logs\bakery_log.txt"

EnsureDir(dir) {
    if !DirExist(dir)
        DirCreate dir
}

LogLine(msg) {
    ts := FormatTime(, "HH:mm:ss")
    line := ts "  " msg "`n"
    EnsureDir(APP_ROOT "\lib\logs")
    path := APP_ROOT "\lib\logs\bakery_log.txt"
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
