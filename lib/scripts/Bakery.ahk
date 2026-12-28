#Requires AutoHotkey v2.0
#SingleInstance Force
; ============================================================================
;  Bakery.ahk - standalone Christmas Bakery macro for Rebirth Champions: Ultimate.
;  Runs as its own AutoHotkey v2 process via ScriptRunner alongside other macros
;  and cooperates with SessionGuard busy locks and covered-window watches.
;
;  Flow:
;    1) Teleport to Christmas Bakery (coin icon above Christmas Event Teleport)
;    2) Closed-loop Prompt alignment + Walk to Dough -> press E (with leftover routing)
;    3) Move right to Cutter -> align, E, wait cutting, E + Take verification + pre-oven Dev priority
;    4) Move right to Oven -> align, E, wait green "Perfect!" bar via GDI+, pull E + unbaked recovery
;    5) Move right to Decor (closed-loop Oven X trim) -> align, E, wait dark prompt, E + retry
;    6) Read "Current Cookie" Total Value (verified tables + L1/L2/L3 + cross-check):
;       - Dev-tier: clean Teleport Dev path -> Counter -> Helpers -> Counter, wait Dev only
;       - VIP-tier: bench -> Helpers -> Counter, wait VIP or Dev Customer
;       - Otherwise: deposit on Sell Shelf and loop (walk-back or periodic teleport resync)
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

global Cfg := LoadBakerySettings()
global StatePath := ScriptRunner.BakeryStatePath
global StopFlag := ScriptRunner.BakeryStopFlag
global PauseFlag := ScriptRunner.BakeryPauseFlag
global Held := Map()
global Stats := {phase: "starting", loops: 0, cookiesMade: 0, cookiesSold: 0, vipSold: 0, devSold: 0, lastValue: 0, bestValue: 0, vipsSkipped: 0, retries: 0, ocrFixes: 0, shelfOffsetX: 0, shelfOffsetZ: 0, decorTrimX: 0, loopDx: 0, loopDz: 0}
global LastCookieCardText := ""
global LastCookieInfo := 0
global ForceDecorLeftover := false
global ConsecClearFails := 0
global Zoomed := false
global AlignGain := {x: 0.0016, y: 0.0011}
global AxeEquipped := false
global LastRobloxHwnd := 0
global LastRobloxPid := 0
global InGuardWait := false
global Frames := []
global FrameSeq := 0
global DirReset := false
global RunT0 := A_TickCount

class BakeryStop extends Error {
}

EnsureDir(ScriptRunner.IpcDir)
OnExit(OnBakeryExit)
WriteState()
LogLine(Format("Bakery macro started (PID {}, MinVip={}, MinDev={}, WaitVip={}, WaitDev={}, WalkSpeed={:.1f}, WalkScale={:.3f}x, Align={}, EquipAxe={}, AxeKey={}, Trace={}).", ProcessExist(), Cfg.minVipValue, Cfg.minDevValue, Cfg.waitForVip, Cfg.waitForDev, Cfg.walkSpeed, Cfg.walkScale, Cfg.alignEnabled ? "ON" : "OFF", Cfg.equipAxe, Cfg.axeKey, Cfg.trace))
try Webhook.Event("BakeryStart", "Bakery started", Format("VIP >= {} ({}) | Dev >= {} ({}) | SellUnreadable={}`nWalk {:.1f} ({:.3f}x) | Align={} | AutoDisableSeller={}", FormatValue(Cfg.minVipValue), Cfg.waitForVip ? "ON" : "OFF", FormatValue(Cfg.minDevValue), Cfg.waitForDev ? "ON" : "OFF", Cfg.sellUnreadable, Cfg.walkSpeed, Cfg.walkScale, Cfg.alignEnabled ? "ON" : "OFF", Cfg.autoDisableSeller), 0x5865F2, false, 0)

try {
    Loop {
        CheckFlags()
        try {
            RunBakeryLoop()
            if !FileExist(StopFlag) {
                LogLine("WARNING: Main loop returned unexpectedly — restarting in 3s (never-stop guard).")
                SleepCheck(3000)
                continue
            }
            break
        } catch BakeryStop {
            throw
        } catch Error as e {
            ReleaseAllKeys()
            FlushFrames()
            Stats.phase := "recovering"
            WriteState()
            LogLine("ERROR (auto-recovering in 3s): " e.Message)
            try Webhook.Event("Warn", "Bakery: Auto-recovering", "Caught error (keeping macro running): " e.Message, 0xFAA61A, true, 120)
            SleepCheck(3000)
        }
    }
} catch BakeryStop {
    LogLine("Bakery macro stopped by request.")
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
    global Cfg, Stats, ForceDecorLeftover
    firstCycle := true
    loopsSinceReset := 0
    consecUnreadable := 0
    consecUnbakedResets := 0
    Loop {
        CheckFlags()
        skipToOven := false
        didPreOvenReset := false
        Cfg := LoadBakerySettings()

        YieldToSessionGuardIfNeeded()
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
            WalkToDoughStation()
            loopsSinceReset := 0
        } else {
            Stats.phase := "walking"
            WriteState()
            LogLine("Walk-back loop " (loopsSinceReset + 1) (Cfg.resetEveryLoops > 0 ? "/" Cfg.resetEveryLoops : "") ".")
            WalkLeftToDoughStation()
        }
        firstCycle := false

        ; 1. Dough Station (E with verified retry; NEVER throw a high-value or unreadable leftover cookie onto Sell Shelf)
        Stats.phase := "dough"
        WriteState()
        if needReset
            AlignStation("Dough")
        else
            AlignDoughAfterWalkBack(&loopsSinceReset)
        Stats.loopDx := 0
        Stats.loopDz := 0
        CaptureFrame("st1_dough_before")
        gotDough := false
        if IsCurrentCookieVisible() {
            res := HandleLeftoverCookieAtDough()
            if !res
                return
            if (res = 2) {
                gotDough := true
            } else if (res = 3) {
                gotDough := true
                skipToOven := true
            } else {
                firstCycle := true
                FlushFrames()
                continue
            }
        }
        if !gotDough {
            LogLine("Station 1: Grabbing dough...")
            maxDoughTries := needReset ? 3 : 4
            Loop maxDoughTries {
                CheckFlags()
                if (A_Index > 1) {
                    Stats.retries += 1
                    if (!needReset && A_Index = 3) {
                        LogLine("Dough: still missed — nudging left 90ms and retrying E (" (A_Index - 1) "/" (maxDoughTries - 1) ")...")
                        HoldWalkMs(Cfg.leftKey, 90)
                        SleepCheck(30)
                    } else if (!needReset && A_Index >= 4) {
                        LogLine("Dough: still missed — nudging forward 160ms and retrying E (" (A_Index - 1) "/" (maxDoughTries - 1) ")...")
                        HoldWalkMs(Cfg.forwardKey, 160)
                        SleepCheck(30)
                    } else {
                        LogLine("Dough: input did not register — retrying E (" (A_Index - 1) "/" (maxDoughTries - 1) ")...")
                        try Webhook.Event("BakeryRetry", "Bakery: Dough E retry", "Dough input missed — retried E (" (A_Index - 1) "/" (maxDoughTries - 1) ").", 0xFAA61A, false, 45, false, "", "BakeryRetry:dough")
                        SleepCheck(120)
                    }
                }
                TapKey(Cfg.interactKey)
                tDoughEnd := A_TickCount + Cfg.afterDoughMs
                SleepCheck(Min(100, Cfg.afterDoughMs))
                while (A_TickCount < tDoughEnd) {
                    if IsCurrentCookieVisible() {
                        gotDough := true
                        break
                    }
                    SleepCheck(45)
                }
                CaptureFrame("st1_dough_after" (A_Index > 1 ? "_r" A_Index : ""))
                if (gotDough || IsCurrentCookieVisible()) {
                    gotDough := true
                    break
                }
                if VerifyStationToast("dough", "i)\bd[o0][uv]gh", A_Index = maxDoughTries ? 3 : 1, A_Index = maxDoughTries) {
                    gotDough := true
                    break
                }
            }
            if (gotDough && !skipToOven) {
                dStage := ReadCookieStage(true)
                if (dStage = "oven") {
                    LogLine("Cookie card shows dough + shape + ??? — skipping Cutter, routing straight to Oven.")
                    skipToOven := true
                } else if (dStage = "decor_or_shelf") {
                    LogLine("Cookie card already shows all 3 lines at Dough — routing to finished-cookie handler.")
                    res := HandleLeftoverCookieAtDough()
                    if !res
                        return
                    firstCycle := true
                    FlushFrames()
                    continue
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
                else if (res = 3) {
                    gotDough := true
                    skipToOven := true
                }
            }
            if !gotDough {
                firstCycle := true
                FlushFrames()
                continue
            }
        }

        ; 2. Cookie Cutter (move right, nudge forward, E with state-checked retry, wait, pixel-verified take E)
        postCutStage := skipToOven ? "oven" : ""
        if !skipToOven {
            Stats.phase := "cutter"
            WriteState()
            HoldWalkMs(Cfg.rightKey, Cfg.cutterStepMs)
            HoldWalkMs(Cfg.forwardKey, Cfg.cutterForwardMs)
            SleepCheck(30)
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
            TapKey(Cfg.interactKey)
            SleepCheck(140)
            postCutStage := ReadCookieStage(true)
            if (postCutStage != "oven") {
                cutterTaken := (CutterPromptState() != "take")
                if !cutterTaken {
                    Loop 2 {
                        CheckFlags()
                        Stats.retries += 1
                        LogLine("Cutter: 'Take Cookie' prompt still showing — retrying E (" A_Index "/2)...")
                        try Webhook.Event("BakeryRetry", "Bakery: Cutter Take retry", "'Take Cookie' prompt stayed open — retried E (" A_Index "/2).", 0xFAA61A, false, 45, false, "", "BakeryRetry:cutter")
                        if (A_Index = 2)
                            AlignStation("Cutter")
                        TapKey(Cfg.interactKey)
                        SleepCheck(300)
                        if (CutterPromptState() != "take") {
                            cutterTaken := true
                            break
                        }
                    }
                }
                if (!cutterTaken && CutterPromptState() = "take") {
                    Stats.retries += 1
                    LogLine("FAILSAFE: 'Take Cookie' still open after 3 tries — re-aligning Cutter (search) and retrying E...")
                    try Webhook.Event("BakeryRetry", "Bakery: Cutter Take recovery", "'Take Cookie' stayed open after 3 tries — probing Cutter alignment to avoid leaving cookie behind.", 0xED4245, true, 30, false, "", "BakeryRetry:cutter_stuck")
                    AlignStation("Cutter", true)
                    Loop 2 {
                        CheckFlags()
                        TapKey(Cfg.interactKey)
                        SleepCheck(320)
                        if (CutterPromptState() != "take") {
                            cutterTaken := true
                            break
                        }
                    }
                    if (!cutterTaken && CutterPromptState() = "take") {
                        LogLine("WARNING: Cookie still stuck in Cutter after recovery — resetting loop instead of walking to Oven empty-handed.")
                        firstCycle := true
                        FlushFrames()
                        continue
                    }
                }
                postCutStage := ReadCookieStage()
                if (postCutStage = "cutter") {
                    Stats.retries += 1
                    LogLine("Cutter: card still shows dough + ??? — re-aligning and re-cutting in place...")
                    AlignStation("Cutter", true)
                    TapKey(Cfg.interactKey)
                    WaitCuttingDoneWithRetry()
                    TapKey(Cfg.interactKey)
                    SleepCheck(280)
                    if (CutterPromptState() = "take") {
                        TapKey(Cfg.interactKey)
                        SleepCheck(280)
                    }
                    postCutStage := ReadCookieStage()
                } else if (postCutStage = "none") {
                    Stats.retries += 1
                    LogLine("Cutter: no cookie card visible after Take — retrying E to pick up from Cutter...")
                    AlignStation("Cutter", true)
                    TapKey(Cfg.interactKey)
                    SleepCheck(300)
                    postCutStage := ReadCookieStage()
                }
            }
            devHint := ReadPreOvenDevPriority()
            if (devHint != "") {
                didPreOvenReset := true
                ResetToOvenForRareCookie(devHint, &loopsSinceReset)
            }
        } else {
            LogLine("Skipping Cookie Cutter — routing leftover unbaked (???) cookie straight to Oven.")
            devHint := ReadPreOvenDevPriority()
            if (devHint != "") {
                didPreOvenReset := true
                ResetToOvenForRareCookie(devHint, &loopsSinceReset)
            }
        }

        ; 3. Oven (step back to clear hearth edge, move right, E with green-bar retry, wait until "Perfect!", verified pull E)
        Stats.phase := "oven"
        WriteState()
        if !didPreOvenReset {
            if skipToOven {
                HoldWalkMs(Cfg.backKey, 150)
                HoldWalkMs(Cfg.rightKey, Max(100, Cfg.cutterStepMs + Cfg.ovenStepMs))
                HoldWalkMs(Cfg.forwardKey, Max(80, 150 + Cfg.cutterForwardMs - Cfg.ovenBackMs + Cfg.ovenForwardMs))
                SleepCheck(30)
            } else {
                HoldWalkMs(Cfg.backKey, Cfg.ovenBackMs)
                HoldWalkMs(Cfg.rightKey, Cfg.ovenStepMs)
                HoldWalkMs(Cfg.forwardKey, Cfg.ovenForwardMs)
                SleepCheck(30)
            }
        }
        skipOvenStep := false
        preOvenStage := (postCutStage = "oven" || didPreOvenReset) ? "oven" : ReadCookieStage()
        if (preOvenStage = "cutter") {
            ; Still uncut dough ("L1 + ??? + ???") — step back left to Cutter instead of wasting Oven.
            Stats.retries += 1
            LogLine("Oven: card still shows dough + ??? — stepping back left to Cutter before baking.")
            HoldWalkMs(Cfg.backKey, Cfg.ovenForwardMs)
            HoldWalkMs(Cfg.leftKey, Cfg.ovenStepMs)
            HoldWalkMs(Cfg.forwardKey, Cfg.ovenBackMs)
            SleepCheck(30)
            AlignStation("Cutter", true)
            TapKey(Cfg.interactKey)
            WaitCuttingDoneWithRetry()
            TapKey(Cfg.interactKey)
            SleepCheck(300)
            if (CutterPromptState() = "take") {
                TapKey(Cfg.interactKey)
                SleepCheck(300)
            }
            if (!didPreOvenReset && (devHint := ReadPreOvenDevPriority()) != "") {
                didPreOvenReset := true
                ResetToOvenForRareCookie(devHint, &loopsSinceReset)
            } else {
                HoldWalkMs(Cfg.backKey, Cfg.ovenBackMs)
                HoldWalkMs(Cfg.rightKey, Cfg.ovenStepMs)
                HoldWalkMs(Cfg.forwardKey, Cfg.ovenForwardMs)
                SleepCheck(30)
            }
        } else if (preOvenStage = "decor_or_shelf") {
            LogLine("Oven: card already shows all 3 lines — skipping Oven and going straight to Decor.")
            skipOvenStep := true
        }
        if skipOvenStep {
            gotPerfect := true
            ovenRes := {ok: true, zoneMid: -1, zoneY0: -1, zoneCols: 0}
        } else {
            AlignStation("Oven")
            CaptureFrame("st3_oven_before")
            LogLine("Station 3: Baking cookie — waiting for Perfect!...")
            TapKey(Cfg.interactKey)
            ovenRes := WaitOvenPerfect(Cfg.ovenTimeoutMs)
            gotPerfect := ovenRes.ok
            CaptureFrame(gotPerfect ? "st3_oven_perfect" : "st3_oven_timeout")
            TapKey(Cfg.interactKey)
            if gotPerfect {
                SleepCheck(200)
                Loop 2 {
                    CheckFlags()
                    if !FindOvenGreenZone(true)
                        break
                    Stats.retries += 1
                    LogLine("Oven: baking bar still visible after pull — retrying E (" A_Index "/2)...")
                    try Webhook.Event("BakeryRetry", "Bakery: Oven pull retry", "Baking bar stayed visible after pull — retried E (" A_Index "/2).", 0xFAA61A, false, 45, false, "", "BakeryRetry:oven_pull")
                    TapKey(Cfg.interactKey)
                    SleepCheck(220)
                }
            } else {
                SleepCheck(Cfg.afterOvenMs)
                ; If the timeout E actually started baking late, wait for the active bar instead of walking away.
                if (ovenRes.zoneMid < 0 && FindOvenGreenZone(true)) {
                    LogLine("Oven: baking bar appeared after timeout E — waiting for Perfect!...")
                    ovenRes := WaitOvenPerfect(Cfg.ovenTimeoutMs)
                    gotPerfect := ovenRes.ok
                    CaptureFrame(gotPerfect ? "st3_oven_late_perfect" : "st3_oven_late_timeout")
                    TapKey(Cfg.interactKey)
                    if gotPerfect {
                        SleepCheck(200)
                        Loop 2 {
                            CheckFlags()
                            if !FindOvenGreenZone(true)
                                break
                            Stats.retries += 1
                            TapKey(Cfg.interactKey)
                            SleepCheck(220)
                        }
                    } else {
                        SleepCheck(Cfg.afterOvenMs)
                    }
                }
                ; Recover when the card confirms cut-but-unbaked (dough + shape + ???).
                postOvenStage := ReadCookieStage()
                if (!gotPerfect && postOvenStage != "decor_or_shelf" && (postOvenStage = "oven" || IsCookieCardUnbaked())) {
                    Stats.retries += 1
                    LogLine("Oven: cookie still unbaked (???) — re-aligning and retrying in place...")
                    AlignStation("Oven", true)
                    TapKey(Cfg.interactKey)
                    ovenRes := WaitOvenPerfect(Cfg.ovenTimeoutMs)
                    gotPerfect := ovenRes.ok
                    CaptureFrame(gotPerfect ? "st3_oven_inplace_perfect" : "st3_oven_inplace_timeout")
                    TapKey(Cfg.interactKey)
                    if gotPerfect {
                        SleepCheck(200)
                        Loop 2 {
                            CheckFlags()
                            if !FindOvenGreenZone(true)
                                break
                            Stats.retries += 1
                            TapKey(Cfg.interactKey)
                            SleepCheck(220)
                        }
                    } else {
                        SleepCheck(Cfg.afterOvenMs)
                    }
                    postOvenStage := ReadCookieStage()
                    if (!gotPerfect && postOvenStage != "decor_or_shelf" && (postOvenStage = "oven" || IsCookieCardUnbaked())) {
                        LogLine("FAILSAFE: Cookie remained unbaked (???) after in-place retry — teleport-resetting straight to Oven.")
                        try Webhook.Event("BakeryRetry", "Bakery: Unbaked cookie recovery", "Cookie stayed unbaked (???) after in-place Oven retry — teleport-resetting straight to Oven.", 0xFAA61A, false, 45, false, "", "BakeryRetry:unbaked")
                        TeleportToOvenAligned(&loopsSinceReset)
                        AlignStation("Oven")
                        CaptureFrame("st3_oven_retry_before")
                        TapKey(Cfg.interactKey)
                        ovenRes := WaitOvenPerfect(Cfg.ovenTimeoutMs)
                        gotPerfect := ovenRes.ok
                        CaptureFrame(gotPerfect ? "st3_oven_retry_perfect" : "st3_oven_retry_timeout")
                        TapKey(Cfg.interactKey)
                        if gotPerfect {
                            SleepCheck(200)
                            Loop 2 {
                                CheckFlags()
                                if !FindOvenGreenZone(true)
                                    break
                                Stats.retries += 1
                                TapKey(Cfg.interactKey)
                                SleepCheck(220)
                            }
                        } else {
                            SleepCheck(Cfg.afterOvenMs)
                        }
                        if (!gotPerfect && ReadCookieStage() = "oven") {
                            consecUnbakedResets += 1
                            LogLine("WARNING: Cookie remained unbaked (???) after aligned Oven retry (#" consecUnbakedResets ") — resetting loop instead of walking to Decor.")
                            SleepCheck(consecUnbakedResets >= 3 ? 5000 : 1500)
                            firstCycle := true
                            FlushFrames()
                            continue
                        }
                    }
                }
            }
        }
        if (gotPerfect || ReadCookieStage() = "decor_or_shelf")
            consecUnbakedResets := 0
        LogLine(gotPerfect ? "Oven: Pulled out on Perfect!" : "Oven: Timeout reached — pulled cookie out.")
        CaptureFrame("st3_oven_after")
        if !gotPerfect
            LogLine("FAILSAFE: Oven missed Perfect! — teleport-resetting next cycle.")

        ; 4. Decoration Station (step back to clear oven hearth, move right, nudge forward, E, wait, E to take cookie)
        Stats.phase := "decorate"
        WriteState()
        decorStep := Cfg.decorStepMs
        if (gotPerfect && ovenRes.zoneMid >= 0 && Abs(0.505 - ovenRes.zoneMid) >= 0.035) {
            xTrim := Max(-90, Min(130, Round((0.505 - ovenRes.zoneMid) * 500)))
            decorStep := Max(120, Cfg.decorStepMs - xTrim)
            if Cfg.trace
                LogLine(Format("TRACE Oven-trim: fx={:.3f} -> Decor right {}ms ({:+d}ms)", ovenRes.zoneMid, decorStep, -xTrim))
        }
        Stats.decorTrimX := decorStep - Cfg.decorStepMs
        HoldWalkMs(Cfg.backKey, Cfg.decorBackMs)
        HoldWalkMs(Cfg.rightKey, decorStep)
        HoldWalkMs(Cfg.forwardKey, Cfg.decorForwardMs)
        SleepCheck(30)
        AlignStation("Decor")
        CaptureFrame("st4_decor_before")
        LogLine("Station 4: Decorating cookie...")
        TapKey(Cfg.interactKey)
        decorOk := WaitDecoratingDone()
        CaptureFrame("st4_decor_after")
        TapKey(Cfg.interactKey)
        SleepCheck(50)
        CaptureFrame("st4_decor_taken")
        if (!decorOk && (IsDecoratePromptVisible() || ReadCookieStage() = "oven" || ReadCookieStage() = "cutter")) {
            LogLine("FAILSAFE: Decor did not run (prompt still open or cookie not baked yet) — resetting loop.")
            firstCycle := true
            FlushFrames()
            continue
        }
        if !decorOk {
            if IsDecoratePromptVisible() {
                Stats.retries += 1
                LogLine("Decor: 'Decorate' still visible — retrying in place...")
                AlignStation("Decor", false)
                TapKey(Cfg.interactKey)
                decorOk := WaitDecoratingDone()
                TapKey(Cfg.interactKey)
                SleepCheck(50)
            }
            ForceDecorLeftover := !decorOk
        } else {
            ForceDecorLeftover := false
        }

        ; Verify the Current Cookie card (retry Take once if empty; reset if still uncut/unbaked).
        preValStage := ReadCookieStage()
        if (preValStage = "none") {
            Stats.retries += 1
            LogLine("Decor: no cookie card visible after Take — retrying E...")
            AlignStation("Decor", false)
            TapKey(Cfg.interactKey)
            SleepCheck(180)
            preValStage := ReadCookieStage()
        }
        if (preValStage = "cutter" || preValStage = "oven") {
            LogLine("FAILSAFE: Cookie card shows stage '" preValStage "' after Decor — resetting to route it to the right station instead of Sell Shelf/hold.")
            firstCycle := true
            FlushFrames()
            continue
        }

        Stats.cookiesMade += 1
        Stats.loops += 1

        ; 5. Read Current Cookie Total Value (retry once if unreadable so we never blindly dump a high-value cookie)
        val := ReadCookieValue()
        if (val < 0) {
            SleepCheck(250)
            val := ReadCookieValue()
        }
        Stats.lastValue := val
        cookieInfo := LastCookieInfo
        cookieSummary := CookieDescSummary(cookieInfo)
        cookieNoteLine := (cookieSummary != "") ? ("`nCookie: " cookieSummary) : ""
        isDevHold := (Cfg.waitForDev && val >= 0 && val >= Cfg.minDevValue)
        isVipHold := (!isDevHold && Cfg.waitForVip && val >= 0 && val >= Cfg.minVipValue)
        isBurntClear := (val < 0 && !gotPerfect && !IsHighValueCardHint(LastCookieCardText))
        isSafetyHold := (val < 0 && !isBurntClear && !Cfg.sellUnreadable && (Cfg.waitForVip || Cfg.waitForDev))
        cookieAction := isDevHold ? ("Holding for Dev Customer (>= " FormatValue(Cfg.minDevValue) ")")
            : isVipHold ? ("Holding for VIP/Dev Customer (>= " FormatValue(Cfg.minVipValue) ")")
            : isBurntClear ? "Burnt fallback -> Sell Shelf"
            : isSafetyHold ? "Unreadable safety hold (VIP/Dev)"
            : "Sell Shelf"
        cookieCol := isDevHold ? 0x9B59B6 : isVipHold ? 0xF1C40F : isBurntClear ? 0x95A5A6 : isSafetyHold ? 0xFAA61A : 0x5865F2
        SendCookieWebhook(val, cookieAction, cookieCol, cookieInfo)
        if (val > 0 && val > Stats.bestValue) {
            prevBest := Stats.bestValue
            Stats.bestValue := val
            minBestAlert := Max(1, Cfg.minVipValue)
            if (val >= minBestAlert) {
                tierCol := (Cfg.waitForDev && val >= Cfg.minDevValue) ? 0x9B59B6 : 0xF1C40F
                try Webhook.Event("BakeryRecord", "Bakery: New best cookie!", Format("Value: {} ({}) (prev best: {}){}`nMade: {} | Sold: {} | VIP: {} | Dev: {}", FormatValue(val), FormatExactInt(val), prevBest > 0 ? FormatValue(prevBest) : "none", cookieNoteLine, Stats.cookiesMade, Stats.cookiesSold, Stats.vipSold, Stats.devSold), tierCol, true, 15)
            }
        }
        LogLine("Cookie ready! Total Value: " (val >= 0 ? FormatValue(val) : "unreadable") (cookieSummary != "" ? " [" cookieSummary "]" : "") " (VIP: " FormatValue(Cfg.minVipValue) ", Dev: " FormatValue(Cfg.minDevValue) ")")
        FlushFrames()

        forceReset := false
        if !gotPerfect {
            LogLine("FAILSAFE: Oven missed Perfect! — teleport-resetting next cycle.")
            try Webhook.Event("BakeryRetry", "Bakery: Oven missed Perfect!", "Timed out waiting for Perfect! bar — resetting after clearing cookie.", 0xFAA61A, false, 45, false, "", "BakeryRetry:oven_miss")
            forceReset := true
        } else if (ovenRes.zoneMid >= 0 && (ovenRes.zoneMid < 0.30 || ovenRes.zoneMid > 0.70)) {
            LogLine(Format("FAILSAFE: Oven drifted off center (fx={:.3f}) — teleport-resetting next cycle.", ovenRes.zoneMid))
            try Webhook.Event("BakeryRetry", "Bakery: Oven drift resync", Format("Green bar drifted off center (fx={:.3f}) — teleport-resetting next loop.", ovenRes.zoneMid), 0xFAA61A, false, 45, false, "", "BakeryRetry:drift")
            forceReset := true
        } else if (ovenRes.zoneY0 >= 0.232) {
            LogLine(Format("FAILSAFE: Oven bar shifted low (y0={:.3f}, cols={}) — teleport-resetting next cycle.", ovenRes.zoneY0, ovenRes.zoneCols))
            try Webhook.Event("BakeryRetry", "Bakery: Oven drift resync", Format("Oven bar shifted low (y0={:.3f}, cols={}) — teleport-resetting next loop.", ovenRes.zoneY0, ovenRes.zoneCols), 0xFAA61A, false, 45, false, "", "BakeryRetry:drift")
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

        if isDevHold {
            HandleHighValueCookie(val, true, false, cookieSummary)
            firstCycle := true
        } else if isVipHold {
            HandleHighValueCookie(val, false, false, cookieSummary)
            firstCycle := true
        } else if isBurntClear {
            LogLine("Burnt fallback: oven missed Perfect and cookie is unreadable (no rare dough/shape hint) — placing on Sell Shelf.")
            try Webhook.Event("BakeryBurnt", "Bakery: Burnt cookie cleared", "Oven missed Perfect and card was unreadable (no rare dough/shape) — placed on Sell Shelf." cookieNoteLine, 0x95A5A6, false, 30)
            deposited := DepositToSellShelf()
            if !deposited {
                LogLine("FAILSAFE: Cookie still held after Sell Shelf — teleport-resetting next cycle.")
                forceReset := true
            }
            firstCycle := true
        } else if isSafetyHold {
            LogLine("SAFETY: Cookie value unreadable after retry — holding for VIP/Dev instead of Sell Shelf (SellUnreadable=0).")
            try Webhook.Event("BakerySafety", "Bakery: Unreadable cookie safety hold", "Could not read cookie value after retry — holding for VIP/Dev instead of throwing on Sell Shelf." cookieNoteLine, 0xFAA61A, true, 15)
            HandleHighValueCookie(-1, false, false, cookieSummary)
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
        }
        FlushFrames()
        WriteState()
    }
}

TrySellShelfInteract(waitMs := 0) {
    ms := (waitMs > 0) ? waitMs : Cfg.afterShelfMs
    TapKey(Cfg.interactKey)
    tEnd := A_TickCount + ms
    SleepCheck(Min(85, ms))
    while (A_TickCount < tEnd) {
        if !IsCurrentCookieVisible()
            return true
        SleepCheck(40)
    }
    return !IsCurrentCookieVisible()
}

PlaceHeldCookieOnSellShelf(&dx := 0, countSale := true) {
    global Stats
    dx := 0
    HoldWalkMs(Cfg.backKey, Cfg.shelfBackMs)
    HoldWalkMs(Cfg.rightKey, Cfg.shelfStepMs)
    HoldWalkMs(Cfg.forwardKey, Cfg.shelfForwardMs)
    SleepCheck(30)
    CaptureFrame("shelf_before")
    LogLine("Placing cookie on Sell Shelf...")
    if TrySellShelfInteract(Cfg.afterShelfMs) {
        if countSale
            Stats.cookiesSold += 1
        return true
    }

    Stats.retries += 1
    LogLine("Sell Shelf: cookie still held — retrying E (1/3)...")
    SleepCheck(150)
    if TrySellShelfInteract(220) {
        if countSale
            Stats.cookiesSold += 1
        return true
    }

    Loop 2 {
        stepIdx := A_Index + 1
        LogLine("Sell Shelf: still held — stepping right 90ms and retrying E (" stepIdx "/3)...")
        HoldWalkMs(Cfg.rightKey, 90)
        dx += 90
        SleepCheck(30)
        if TrySellShelfInteract(220) {
            if countSale
                Stats.cookiesSold += 1
            return true
        }
    }
    CaptureFrame("shelf_miss")
    return false
}

DepositToSellShelf() {
    global Stats
    Stats.shelfOffsetX := 0
    Stats.shelfOffsetZ := 0
    Stats.phase := "shelf"
    WriteState()
    dx := 0
    ok := PlaceHeldCookieOnSellShelf(&dx, true)
    Stats.shelfOffsetX := dx
    return ok
}

HandleHighValueCookie(val, devOnly := false, fromLeftover := false, cookieDesc := "") {
    global Stats, LastCookieInfo, ForceDecorLeftover
    valLabel := val >= 0 ? (FormatValue(val) " (" FormatExactInt(val) ")") : "unreadable (safety hold)"
    if (cookieDesc = "")
        cookieDesc := CookieDescSummary(LastCookieInfo)
    descLine := (cookieDesc != "") ? ("`nCookie: " cookieDesc) : ""
    Stats.phase := "walking_helpers"
    WriteState()
    if devOnly {
        LogLine("DEV-TIER cookie (" valLabel " >= " FormatValue(Cfg.minDevValue) ")! Opening Helpers GUI, then pre-walking to Counter to wait for a Dev Customer...")
        try Webhook.Event("BakeryDevReady", "Bakery: Dev-tier cookie ready", "Holding cookie worth " valLabel " (>= " FormatValue(Cfg.minDevValue) ") at Counter for a Dev Customer only — ignoring VIPs." descLine, 0x9B59B6, true, 0)
    } else {
        LogLine("High-value cookie (" valLabel (val >= 0 ? " >= " FormatValue(Cfg.minVipValue) : "") ")! Opening Helpers GUI, then pre-walking to Counter...")
        try Webhook.Event("BakeryVipReady", "Bakery: High-value cookie ready", "Holding cookie worth " valLabel " at Counter for a VIP or Dev Customer." descLine, 0xFAA61A, true, 0)
    }

    if devOnly {
        guiReady := WalkDevPathToHelpersAndCounter()
    } else {
        decorZOffset := fromLeftover ? Max(0, Cfg.cutterForwardMs - Cfg.ovenBackMs + Cfg.ovenForwardMs - Cfg.decorBackMs + Cfg.decorForwardMs) : 0
        helpersBack := Max(100, Cfg.toHelpersBackMs - decorZOffset)
        HoldWalkMs(Cfg.backKey, helpersBack)
        HoldWalkMs(Cfg.rightKey, Cfg.toHelpersRightMs)
        SleepCheck(200)
        CaptureFrame("helpers_before_e")
        guiReady := OpenHelpersPopup(true)
        CaptureFrame("helpers_open")

        HoldWalkMs(Cfg.leftKey, Cfg.benchToCounterLeftMs)
        HoldWalkMs(Cfg.forwardKey, Cfg.benchToCounterMs)
        HoldWalkMs(Cfg.rightKey, Cfg.benchToCounterRightMs)
    }
    SleepCheck(150)
    CaptureFrame("counter_waiting")
    FlushFrames()
    if !guiReady
        LogLine("WARNING: Helpers GUI did not open at bench before pre-walking to Counter.")

    Stats.phase := devOnly ? "waiting_dev" : "waiting_vip"
    WriteState()
    bakeryHwnd := BakeryHwnd()
    ScriptRunner.SetScriptBusy("bakery", false, 0)
    waitT0 := A_TickCount
    skippedThisWait := 0
    roleToast := ""
    waitMaxMs := devOnly ? (Cfg.devWaitMaxSec > 0 ? Cfg.devWaitMaxSec * 1000 : 0) : Cfg.vipWaitMaxSec * 1000
    role := WaitForCustomer(waitMaxMs, devOnly, valLabel, &skippedThisWait, waitT0, &roleToast, &bakeryHwnd)

    if (role = "" && devOnly && Cfg.devTimeoutFallbackVip && Cfg.waitForVip) {
        LogLine("Dev wait timed out after " Cfg.devWaitMaxSec "s — falling back to waiting for VIP/Dev so cookie is not wasted.")
        try Webhook.Event("BakeryTimeout", "Bakery: Dev wait timed out (fallback to VIP)", "Held " valLabel " for " FormatDurSec(Cfg.devWaitMaxSec) " (" skippedThisWait " VIPs skipped). Falling back to VIP/Dev.", 0xFAA61A, true, 15)
        Stats.phase := "waiting_vip"
        WriteState()
        role := WaitForCustomer(Cfg.vipWaitMaxSec * 1000, false, valLabel, &skippedThisWait, waitT0, &roleToast, &bakeryHwnd)
    }

    waitedSec := (A_TickCount - waitT0) // 1000
    Stats.phase := (role = "restarted" || role = "") ? "resetting" : "selling_vip"
    WriteState()
    ScriptRunner.SetScriptBusy("bakery", true, 0)
    WaitForSessionGuardDone()
    EnsureRobloxFocus(bakeryHwnd)

    if (role = "restarted") {
        LogLine("Roblox restarted during customer wait — returning to reset loop to re-zoom camera and re-equip axe.")
        return false
    }
    if (role = "") {
        waitLabel := devOnly ? ("Dev (" Cfg.devWaitMaxSec "s)") : ("VIP/Dev (" Cfg.vipWaitMaxSec "s)")
        LogLine("WARNING: " waitLabel " wait timed out — closing GUI and teleporting back to reset.")
        try Webhook.Event("BakeryTimeout", "Bakery: " waitLabel " wait timed out", "Closing Helpers GUI and resetting after waiting " FormatDurSec(waitedSec) " for " valLabel ".", 0xED4245, true, 15)
        if IsHelpersPopupOpen()
            CloseHelpersPopup()
        return false
    }

    roleName := (role = "dev") ? "Dev Customer" : "VIP Customer"
    LogLine(roleName " approached! [toast: " (roleToast != "" ? SubStr(roleToast, 1, 100) : "?") "] Disabling Helper 5 and selling at Counter...")
    CaptureFrame(role "_detected")
    try Webhook.Event("BakeryApproach", "Bakery: " roleName " approached", "Attempting to sell cookie worth " valLabel " after waiting " FormatDurSec(waitedSec) (skippedThisWait > 0 ? " (" skippedThisWait " VIP(s) skipped)" : "") "." descLine, (role = "dev") ? 0x9B59B6 : 0x3BA55D, true, 0)

    Stats.phase := "selling_vip"
    WriteState()

    sellerDisabled := false
    if Cfg.autoDisableSeller {
        sellerDisabled := SetHelper5State(false, false)
        if !sellerDisabled {
            LogLine("WARNING: Could not confirm Helper 5 (Sell Shelf) was disabled — selling anyway.")
            try Webhook.Event("BakerySaleFail", "Bakery: Helper 5 disable unconfirmed", "Selling " valLabel " to " roleName " anyway." descLine, 0xFAA61A, true, 15)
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
        ForceDecorLeftover := false
        if (role = "dev")
            Stats.devSold += 1
        else
            Stats.vipSold += 1
        Stats.cookiesSold += 1
        LogLine("Sold held cookie (" valLabel ") to " roleName "!" (payout != "" ? " Payout: " payout : ""))
        skipNote := skippedThisWait > 0 ? "`nVIPs skipped while waiting: " skippedThisWait : ""
        payNote := payout != "" ? "`nPayout: " payout : ""
        bonusNote := (!devOnly && role = "dev") ? "`nBonus: Dev showed up during a VIP wait!" : ""
        try Webhook.Event("BakerySale", "Bakery: Sold to " roleName "!", Format("Cookie: {}{} | Waited: {}{}{}{}`nSession: {} made, {} sold (VIP: {}, Dev: {})", valLabel, cookieDesc != "" ? " (" cookieDesc ")" : "", FormatDurSec(waitedSec), payNote, skipNote, bonusNote, Stats.cookiesMade, Stats.cookiesSold, Stats.vipSold, Stats.devSold), (role = "dev") ? 0x9B59B6 : 0x3BA55D, true, 0)
    } else {
        ForceDecorLeftover := true
        LogLine("WARNING: Could not confirm " roleName " sale at Counter.")
        try Webhook.Event("BakerySaleFail", "Bakery: Sale unconfirmed", "Could not confirm selling " valLabel " to " roleName " at the Counter." descLine, 0xED4245, true, 15)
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
    return sold
}

; Clean-slate Dev wait pathing: teleport to Bakery spawn, move Forward + Right into the Counter/Sell hitbox,
; walk straight South onto the Helpers pad, open Helpers GUI, then walk straight North the exact same amount.
WalkDevPathToHelpersAndCounter() {
    global Stats
    Stats.phase := "teleporting"
    WriteState()
    TeleportToBakery()
    SleepCheck(250)

    Stats.phase := "walking_helpers"
    WriteState()
    HoldWalkMs(Cfg.forwardKey, Cfg.devCounterForwardMs)
    HoldWalkMs(Cfg.rightKey, Cfg.devCounterRightMs)
    HoldWalkMs(Cfg.backKey, Cfg.devHelpersDownMs)
    SleepCheck(250)
    CaptureFrame("helpers_before_e")
    probeDx := 0, probeDy := 0
    guiReady := OpenHelpersPopup(true, &probeDx, &probeDy)
    CaptureFrame("helpers_open")

    upMs := Max(100, Cfg.devHelpersDownMs + probeDy)
    HoldWalkMs(Cfg.forwardKey, upMs)
    return guiReady
}

; ---------------------------------------------------- teleport & movement --

TeleportToBakery() {
    round := 0
    Loop {
        round += 1
        Loop 4 {
            CheckFlags()
            EnsureRobloxFocus()
            open := IsTeleportMenuOpen(&tpDbg)
            if !open {
                TapKey(Cfg.tpKey)
                tTpEnd := A_TickCount + 600
                SleepCheck(160)
                while (A_TickCount < tTpEnd) {
                    open := IsTeleportMenuOpen(&tpDbg)
                    if open
                        break
                    SleepCheck(70)
                }
                if !open
                    open := IsTeleportMenuOpen(&tpDbg)
                if !open {
                    SleepCheck(200)
                    open := IsTeleportMenuOpen(&tpDbg)
                }
            }
            if !open {
                if RegExMatch(tpDbg, "i)disconnect|error\s*code|reconnect|different\s*device")
                    MarkSessionRestarted("disconnect modal detected")
                DismissStrayBakeryModal()
                LogLine("Teleport menu did not open — retrying (" A_Index "/4, round " round ") [" tpDbg "]...")
                SleepCheck(400)
                open := IsTeleportMenuOpen(&tpDbg)
                if !open {
                    CaptureFrame("tp_blocked_" A_Index)
                    FlushFrames()
                    SleepCheck(250)
                    continue
                }
            }
            CaptureFrame("tp_menu_open_" A_Index)
            pos := 0
            if (Cfg.coinBtnSaved && A_Index = 1 && round = 1)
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
            LogLine("Teleport menu still open — retrying (" A_Index "/4, round " round ")...")
            CaptureFrame("tp_miss_" A_Index)
            FlushFrames()
            TapKey(Cfg.tpKey)
            SleepCheck(300)
        }
        LogLine("WARNING: Could not confirm teleport after round " round " — waiting 3s and retrying (never-stop guard).")
        try Webhook.Event("BakeryRetry", "Bakery: Teleport retry", "Teleport blocked after 4 tries (round " round ") — retrying.", 0xFAA61A, true, 120, false, "", "BakeryRetry:tp")
        SleepCheck(3000)
    }
}

SetupCamera() {
    global Zoomed
    hwnd := BakeryHwnd()
    if !hwnd
        return
    WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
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
    lastDir := {x: 0, y: 0}
    Loop 3 {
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
        if ((signed > 0 && lastDir.%axis% < 0) || (signed < 0 && lastDir.%axis% > 0)) {
            if Cfg.trace
                LogLine(Format("TRACE Align {}: aborting oscillation on {} ({}ms after {}ms)", name, axis, signed, lastDir.%axis%))
            break
        }
        lastDir.%axis% := signed
        HoldWalkMs(key, ms)
        nudges += 1
        SleepCheck(110)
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
            if (gObs < -0.0003) {
                if Cfg.trace
                    LogLine(Format("TRACE Align {}: prompt moved wrong way on {} (g={:.4f}) — stopping.", name, axis, gObs))
                p := q
                break
            }
            if (gObs >= 0.0008 && gObs <= 0.0030) {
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
        SleepCheck(110)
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
    SleepCheck(80)
    return 0
}

LocatePrompt(name, tx, ty, gateX, gateY, verifyText := false) {
    hwnd := BakeryHwnd()
    if (!hwnd || !EnsureGdip())
        return 0
    boxes := []
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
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
    hwnd := BakeryHwnd()
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
        rx := Round(cx + cw * Max(0, box.x - 0.01)), ry := Round(cy + ch * Max(0, box.y - 0.01))
        rw := Round(cw * (box.w + 0.02)), rh := Round(ch * (box.h + 0.02))
        txt := OcrRectPadded(rx, ry, rw, rh, 2.5, 16)
        pat := (name = "Dough") ? "i)d[o0][uv][gqch]h?|tak[e3c]\s*d[o0][uv]"
            : (name = "Cutter") ? "i)c[uv]tt?[e3c]r|\bc[uv][tl1!i]\b|c[o0]{2}k[e3c]|tak[e3c]\s*c[o0]{2}k"
            : (name = "Oven") ? "i)[o0][uv][e3c]n|\bb[a4]k[e3c]\b"
            : (name = "Shelf") ? "i)(?:s[e3]ll\s*sh[e3]lf|\bsh[e3]lf\b|pl[a4]c[e3])"
            : (name = "Helpers") ? "i)(?:bakery\s*help|helper)"
            : "i)d[e3c]c[o0]r"
        return RegExMatch(txt, pat) > 0
    }
    return false
}

PromptBoxesInBitmap(pBmp, bw, bh) {
    rx0 := 0, rx1 := Round(bw * 0.99)
    ry0 := Round(bh * 0.22), ry1 := Round(bh * 0.68)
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
        if (out.Length >= 4)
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
    SleepCheck(150)
}

WalkSpawnToOven() {
    ovenFwd := Max(100, Cfg.doughForwardMs + Cfg.cutterForwardMs - Cfg.ovenBackMs + Cfg.ovenForwardMs)
    ovenDx := Cfg.cutterStepMs + Cfg.ovenStepMs - Cfg.doughLeftMs
    HoldWalkMs(Cfg.forwardKey, ovenFwd)
    if (ovenDx > 0)
        HoldWalkMs(Cfg.rightKey, ovenDx)
    else if (ovenDx < 0)
        HoldWalkMs(Cfg.leftKey, -ovenDx)
    SleepCheck(120)
}

TeleportToOvenAligned(&loopsSinceReset) {
    Stats.phase := "teleporting"
    WriteState()
    TeleportToBakery()
    SetupCamera()
    if (Cfg.equipAxe && !AxeEquipped)
        EquipAxe()
    WalkSpawnToOven()
    loopsSinceReset := 0
    Stats.phase := "oven"
    WriteState()
}

ResetToOvenForRareCookie(devSummary, &loopsSinceReset) {
    LogLine("PRIORITY COOKIE: " devSummary " (>= " FormatValue(Cfg.minDevValue) ") detected before Oven — teleport-resetting to guarantee alignment!")
    try Webhook.Event("BakerySafety", "Bakery: Priority Dev cookie detected", devSummary " (>= " FormatValue(Cfg.minDevValue) ") spotted before Oven — resetting to spawn for guaranteed alignment.", 0x9B59B6, true, 15)
    TeleportToOvenAligned(&loopsSinceReset)
}

AlignDoughAfterWalkBack(&loopsSinceReset) {
    global Stats
    if !Cfg.alignEnabled
        return -1
    if AlignStation("Dough")
        return 1
    DismissStrayBakeryModal()
    if AlignStation("Dough")
        return 1

    ; Walk-back usually lands slightly short (right) and/or back (south) of Dough: probe left & forward to snap back onto the prompt.
    curX := 0, curZ := 0
    probes := [[-90, 0], [0, 85], [-90, 85], [-175, 85], [-175, 0], [85, 85]]
    for off in probes {
        CheckFlags()
        dx := off[1] - curX, dz := off[2] - curZ
        if (dz != 0)
            HoldWalkMs(dz > 0 ? Cfg.forwardKey : Cfg.backKey, Abs(dz))
        if (dx != 0)
            HoldWalkMs(dx > 0 ? Cfg.rightKey : Cfg.leftKey, Abs(dx))
        curX := off[1], curZ := off[2]
        SleepCheck(90)
        p := LocatePrompt("Dough", Cfg.alignDoughX, Cfg.alignDoughY, 0.36, 0.24, true)
        if p {
            if Cfg.trace
                LogLine(Format("Walk-back: recovered Dough prompt at probe ({}ms, {}ms) — aligning.", curX, curZ))
            return AlignStation("Dough")
        }
    }

    if !IsCurrentCookieVisible() {
        LogLine("Walk-back lost Dough prompt after probing — teleport-resetting cleanly before Station 1.")
        try Webhook.Event("BakeryRetry", "Bakery: Walk-back drift reset", "Could not re-locate Dough after walk-back — teleport-resetting instead of walking blind.", 0xFAA61A, false, 45, false, "", "BakeryRetry:walkback")
        TeleportToBakery()
        SetupCamera()
        if (Cfg.equipAxe && !AxeEquipped)
            EquipAxe()
        WalkToDoughStation()
        loopsSinceReset := 0
        return AlignStation("Dough")
    }
    return 0
}

DismissStrayBakeryModal() {
    hwnd := BakeryHwnd()
    if !hwnd
        return false
    hasModal() {
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
        txt := OcrRectPadded(Round(cx + cw * 0.20), Round(cy + ch * 0.18), Round(cw * 0.60), Round(ch * 0.56), 1.5, 16)
        return RegExMatch(txt, "i)(?:\d+\s*/\s*\d+\s*collect|bakery\s*[il1]nd[e3]x|unequip|cookie\s*cut.*\bsell\s*sh[e3]lf)") > 0
    }
    try {
        if !hasModal()
            return false
        LogLine("Closing stray modal blocking screen...")
        ClickClientFrac(0.781, 0.317)
        SleepCheck(280)
        if hasModal() {
            ClickClientFrac(0.768, 0.220)
            SleepCheck(250)
        }
        return true
    }
    return false
}

WalkLeftToDoughStation() {
    global Stats
    baseX := Cfg.shelfStepMs + Cfg.decorStepMs + Cfg.ovenStepMs + Cfg.cutterStepMs
    extraX := Stats.HasOwnProp("shelfOffsetX") ? Stats.shelfOffsetX : 0
    trimX := Stats.HasOwnProp("decorTrimX") ? Stats.decorTrimX : 0
    trackedX := (Stats.HasOwnProp("loopDx") && Stats.loopDx > 600) ? Stats.loopDx : (baseX + trimX + extraX)
    totalLeft := Max(100, Min(1850, trackedX + Cfg.walkBackPadMs))

    baseZ := Cfg.cutterForwardMs - Cfg.ovenBackMs + Cfg.ovenForwardMs - Cfg.decorBackMs + Cfg.decorForwardMs - Cfg.shelfBackMs + Cfg.shelfForwardMs
    curZ := (Stats.HasOwnProp("loopDz") && Abs(Stats.loopDz) <= 500) ? Stats.loopDz : baseZ
    ; Stay ~105ms south of counter line while walking left (never push all the way back into Bakery Index).
    backClear := Max(0, Min(135, 105 + curZ))
    fwdReturn := Max(50, Min(320, -(curZ - backClear) + 20))

    if Cfg.trace
        LogLine(Format("TRACE Walk-back: left={}ms (tracked={}ms) back={}ms fwd={}ms (curZ={}ms)", totalLeft, Stats.loopDx, backClear, fwdReturn, curZ))

    Stats.shelfOffsetX := 0
    Stats.shelfOffsetZ := 0
    Stats.decorTrimX := 0
    if (backClear > 0)
        HoldWalkMs(Cfg.backKey, backClear)
    HoldWalkMs(Cfg.leftKey, totalLeft)
    HoldWalkMs(Cfg.forwardKey, fwdReturn)
    SleepCheck(150)
}

TurnAround() {
    HoldKeyMs(Cfg.turnKey, Cfg.turn180Ms)
    SleepCheck(100)
}

; ----------------------------------------------- Bakery Helpers (Helper 5) --

SetHelper5State(enableSeller, closeAfter := true) {
    wantColor := enableSeller ? "red" : "green"
    if !OpenHelpersPopup(false)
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

OpenHelpersPopup(allowSearch := true, &netDx := 0, &netDy := 0) {
    netDx := 0, netDy := 0
    if IsHelpersPopupOpen()
        return true
    TapKey(Cfg.interactKey)
    SleepCheck(650)
    if IsHelpersPopupOpen()
        return true
    if !allowSearch
        return false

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
            netDx := dx, netDy := dy
            if Cfg.trace
                LogLine("TRACE Helpers popup opened after probe '" p.label "' (dx=" dx ", dy=" dy ").")
            try Webhook.Event("BakeryRetry", "Bakery: Helpers bench drift recovered", "Opened Helpers GUI via '" p.label "' probe (dx=" dx "ms, dy=" dy "ms).", 0xFAA61A, false, 45, false, "", "BakeryRetry:helpers")
            return true
        }
    }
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
    hwnd := BakeryHwnd()
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
        txt := OcrRectPadded(Round(cx + cw * 0.18), Round(cy + ch * 0.25), Round(cw * 0.64), Round(ch * 0.43), 1.5, 16)
        if RegExMatch(txt, "i)unequip")
            return true
        hits := 0
        for pat in ["i)bakery\s*help", "i)sell\s*shelf", "i)dough\s*station", "i)cookie\s*cut", "i)decoration\s*st", "i)\bequip\b"] {
            if RegExMatch(txt, pat)
                hits += 1
        }
        if (hits >= 2)
            return true
        if Cfg.trace
            LogLine("TRACE Helpers popup miss [" RegExReplace(txt, "[\r\n]+", " | ") "]")
        return false
    }
    return false
}

MenuOpenTextMatch(text) {
    return RegExMatch(text, "i)Te[l1]eport|Chr[il]stmas\s*E[vy]ent") > 0
        || (RegExMatch(text, "i)\bSpawn\b") > 0 && RegExMatch(text, "i)\b(?:E[vy]ent|Maps|Search)\b") > 0)
}

IsTeleportMenuOpen(&dbg := "") {
    dbg := ""
    hwnd := BakeryHwnd()
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
        text := OCR.FromRect(Round(cx + cw * 0.20), Round(cy + ch * 0.18), Round(cw * 0.60), Round(ch * 0.62), {scale: 1.5}).Text
        if MenuOpenTextMatch(text)
            return true
        text2 := OCR.FromRect(Round(cx + cw * 0.24), Round(cy + ch * 0.22), Round(cw * 0.52), Round(ch * 0.52), {scale: 2.0}).Text
        if MenuOpenTextMatch(text2)
            return true
        dbg := SubStr(Trim(RegExReplace(text " | " text2, "[\r\n]+", " ")), 1, 90)
        if Cfg.trace
            LogLine("TRACE MenuOpen miss [" StrReplace(text, "`n", " | ") "] [" StrReplace(text2, "`n", " | ") "]")
        return false
    }
    return false
}

FindBakeryCoinButton() {
    hwnd := BakeryHwnd()
    if !hwnd
        return 0
    try {
        if (WinGetMinMax("ahk_id " hwnd) = -1)
            return 0
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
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
                try Webhook.Event("BakeryRetry", "Bakery: Cutter start retry", "'Cut' prompt stayed visible — retried E (" retries "/2).", 0xFAA61A, false, 45, false, "", "BakeryRetry:cutter_start")
                TapKey(Cfg.interactKey)
                tEnd := A_TickCount + Cfg.cutterWaitMs
                nextCheck := A_TickCount + 550
                continue
            }
            nextCheck := A_TickCount + 250
        }
        SleepCheck(30)
    }
    return CutterPromptState() = "take"
}

CutterPromptState() {
    hwnd := BakeryHwnd()
    if !hwnd
        return ""
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
        txt := OcrRectPadded(Round(cx + cw * 0.23), Round(cy + ch * 0.39), Round(cw * 0.29), Round(ch * 0.17), 2.5, 16)
        if RegExMatch(txt, "i)\btak[e3]\b")
            return "take"
        stripped := RegExReplace(txt, "i)c[uv]tt[e3]r", "")
        if RegExMatch(stripped, "i)\bc[uv][tl1!i]\b")
            return "cut"
    }
    return ""
}

WaitDecoratingDone() {
    waitCeil := Max(Cfg.decorWaitMs, 4500)
    tStart := A_TickCount
    tEnd := tStart + waitCeil
    retries := 0
    promptCleared := false
    while (retries < 2) {
        SleepCheck(Min(500, waitCeil))
        if !IsDecoratePromptVisible() {
            promptCleared := true
            break
        }
        SleepCheck(120)
        if !IsDecoratePromptVisible() {
            promptCleared := true
            break
        }
        retries += 1
        Stats.retries += 1
        LogLine("Decor: 'Decorate' prompt still visible — retrying E (" retries "/2)...")
        try Webhook.Event("BakeryRetry", "Bakery: Decor start retry", "Decorate prompt stayed visible — retried E (" retries "/2).", 0xFAA61A, false, 45, false, "", "BakeryRetry:decor")
        TapKey(Cfg.interactKey)
        tStart := A_TickCount
        tEnd := tStart + waitCeil
    }
    if !promptCleared {
        SleepCheck(Min(500, waitCeil))
        if IsDecoratePromptVisible() {
            LogLine("Decor: 'Decorate' prompt never cleared after 2 retries — cookie was not decorated.")
            return false
        }
    }
    remInit := Min(2200, waitCeil) - (A_TickCount - tStart)
    if (remInit > 0)
        SleepCheck(remInit)
    while (A_TickCount < tEnd) {
        CheckFlags()
        pct := DecorPromptDarkPct()
        if (pct >= 0.11) {
            if Cfg.trace
                LogLine(Format("TRACE Decor Take ready at {}ms (dark={:.1f}%)", A_TickCount - tStart, pct * 100))
            return true
        }
        Sleep 20
    }
    if Cfg.trace
        LogLine("TRACE Decor wait hit ceiling (" waitCeil "ms)")
    return false
}

IsDecoratePromptVisible() {
    hwnd := BakeryHwnd()
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
        txt := OcrRectPadded(Round(cx + cw * 0.38), Round(cy + ch * 0.28), Round(cw * 0.26), Round(ch * 0.14), 2.5, 16)
        return RegExMatch(txt, "i)\bd[e3]c[o0]rat[e3]\b") > 0
    }
    return false
}

DecorPromptDarkPct() {
    hwnd := BakeryHwnd()
    if !hwnd || !EnsureGdip()
        return 0.0
    try {
        if (WinGetMinMax("ahk_id " hwnd) = -1)
            return 0.0
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
    } catch {
        return 0.0
    }
    rx := Round(cx + cw * 0.40), ry := Round(cy + ch * 0.28)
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

IsOvenTakeOutVisible() {
    hwnd := BakeryHwnd()
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
        txt := OcrRectPadded(Round(cx + cw * 0.34), Round(cy + ch * 0.33), Round(cw * 0.32), Round(ch * 0.21), 2.5, 16)
        return RegExMatch(txt, "i)t[a4]k[e3c]\s*[o0][uv]t") > 0
    }
    return false
}

WaitOvenPerfect(timeoutMs := 12000) {
    SleepCheck(50)
    tStart := A_TickCount
    tEnd := tStart + timeoutMs
    zone := 0
    mid1 := false, mid2 := false
    retries := 0
    nextRetry := 1400
    highResTimer := false
    try {
        highResTimer := (DllCall("winmm\timeBeginPeriod", "uint", 1) = 0)
        while (A_TickCount < tEnd) {
            CheckFlags()
            elapsed := A_TickCount - tStart
            if !zone {
                zone := FindOvenGreenZone(false)
                if zone
                    LogLine(Format("Oven: zone locked x=({:.4f}..{:.4f}) y=({:.4f}..{:.4f}) cols={} t={}ms", zone.fx0, zone.fx1, zone.fyS, zone.fyE, zone.cols, elapsed))
                else if (retries < 2 && elapsed >= nextRetry) {
                    zone := FindOvenGreenZone(true)
                    if zone {
                        LogLine(Format("Oven: zone locked (relaxed) x=({:.4f}..{:.4f}) y=({:.4f}..{:.4f}) cols={} t={}ms", zone.fx0, zone.fx1, zone.fyS, zone.fyE, zone.cols, elapsed))
                    } else if IsOvenTakeOutVisible() {
                        ; Baking already started ("Take Out" prompt up) — do not re-tap E or walk off probing.
                        retries += 1
                        nextRetry := elapsed + 1400
                        if Cfg.trace
                            LogLine("TRACE Oven: Take Out prompt already visible — keeping wait without retrying E.")
                    } else {
                        retries += 1
                        Stats.retries += 1
                        nextRetry := elapsed + 1400
                        LogLine("Oven: baking bar not detected yet — retrying E (" retries "/2)...")
                        try Webhook.Event("BakeryRetry", "Bakery: Oven start retry", "Baking bar not detected — retried E (" retries "/2).", 0xFAA61A, false, 45, false, "", "BakeryRetry:oven_start")
                        AlignStation("Oven", retries = 1)
                        TapKey(Cfg.interactKey)
                    }
                }
            } else {
                hitX := OvenSliderInZone(zone, false)
                if (hitX >= 0) {
                    LogLine(Format("Oven: slider hit at fx={:.4f} (zone {:.4f}..{:.4f}) t={}ms", hitX, zone.fx0, zone.fx1, elapsed))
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
            Sleep 4
        }
    } finally {
        if highResTimer
            DllCall("winmm\timeEndPeriod", "uint", 1)
    }
    if Cfg.trace
        LogLine("TRACE Oven timeout (zoneLocked=" (zone ? "1" : "0") ")")
    return {ok: false, zoneMid: zone ? (zone.fx0 + zone.fx1) / 2 : -1, zoneY0: zone ? zone.fyS : -1, zoneCols: zone ? zone.cols : 0}
}

FindOvenGreenZone(relaxed := false) {
    hwnd := BakeryHwnd()
    if !hwnd
        return 0
    try {
        if (WinGetMinMax("ahk_id " hwnd) = -1)
            return 0
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
    } catch {
        return 0
    }
    if (cw < 200 || ch < 150 || !EnsureGdip())
        return 0
    rx := Round(cx + cw * 0.05), ry := Round(cy + ch * 0.105)
    rw := Max(4, Round(cw * 0.948)), rh := Max(4, Round(ch * 0.275))
    cardX0 := Round(cw * 0.680) - (rx - cx)
    cardX1 := Round(cw * 0.870) - (rx - cx)
    hbm := OCR.CreateHBitmap(rx, ry, rw, rh, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return 0
    rect := Buffer(16, 0), bmd := Buffer(A_PtrSize = 8 ? 32 : 24, 0)
    NumPut("int", 0, "int", 0, "int", rw, "int", rh, rect, 0)
    if DllCall("gdiplus\GdipBitmapLockBits", "ptr", pBmp, "ptr", rect, "uint", 1, "int", 0x26200A, "ptr", bmd) {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
        return 0
    }
    try {
        stride := NumGet(bmd, 8, "int")
        scan0 := NumGet(bmd, 16, "ptr")
        minRun := Max(16, Round(ch * 0.026))
        minCols := relaxed ? Max(4, Round(cw * 0.0048)) : Max(5, Round(cw * 0.0055))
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
            gRun := 0, maxRun := 0, rStart := 0, bYS := 0, bYE := 0
            ptr := scan0 + x * 4
            y := 0
            while (y < rh) {
                argb := NumGet(ptr, "uint")
                r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                if (g >= 180 && (g - r) >= 45 && (g - b) >= 70) {
                    if (gRun = 0)
                        rStart := y
                    gRun += 1
                    if (gRun > maxRun) {
                        maxRun := gRun
                        bYS := rStart
                        bYE := y
                    }
                } else {
                    gRun := 0
                }
                ptr += stride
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
        maxBorderDy := Max(6, Round(ch * 0.014))
        sideOff := Max(6, Round(cw * 0.008))
        for cand in cands {
            if (cand.cols <= bestCols)
                continue
            if !OvenCandHasBarFrame(scan0, stride, rw, rh, cand, maxBorderDy, sideOff)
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
        DllCall("gdiplus\GdipBitmapUnlockBits", "ptr", pBmp, "ptr", bmd)
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
}

IsOvenBarBorderPx(r, g, b) {
    if (r <= 115 && g <= 95 && b <= 95 && (r + g + b) <= 245)
        return true
    ; Scaled/anti-aliased maroon-brown bar outline against warm orange flame/bar background.
    return (r <= 175 && g <= 90 && b <= 85 && (r - g) >= 50 && (r + g + b) <= 305)
}

OvenCandHasBarFrame(scan0, stride, rw, rh, cand, maxBorderDy := 8, sideOff := 8) {
    midX := (cand.x0 + cand.x1) // 2
    midY := (cand.yS + cand.yE) // 2
    xs := [Min(rw - 1, cand.x0 + 2), midX, Max(0, cand.x1 - 2)]
    topDark := false, botDark := false
    dy := 1
    while (dy <= maxBorderDy) {
        for px in xs {
            if (!topDark && cand.yS - dy >= 0) {
                argb := NumGet(scan0 + (cand.yS - dy) * stride + px * 4, "uint")
                if IsOvenBarBorderPx((argb >> 16) & 0xFF, (argb >> 8) & 0xFF, argb & 0xFF)
                    topDark := true
            }
            if (!botDark && cand.yE + dy < rh) {
                argb := NumGet(scan0 + (cand.yE + dy) * stride + px * 4, "uint")
                if IsOvenBarBorderPx((argb >> 16) & 0xFF, (argb >> 8) & 0xFF, argb & 0xFF)
                    botDark := true
            }
        }
        if (topDark && botDark)
            break
        dy += 1
    }
    if (!topDark || !botDark)
        return false
    for sx in [cand.x0 - sideOff, cand.x0 - sideOff - 4, cand.x1 + sideOff, cand.x1 + sideOff + 4] {
        if (sx < 0 || sx >= rw)
            continue
        argb := NumGet(scan0 + midY * stride + sx * 4, "uint")
        r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
        if (r >= 210 && g >= 150 && b <= 110)
            return true
    }
    return false
}

OvenSliderInZone(zone, relaxed := false) {
    if !EnsureGdip()
        return -1
    rw := Max(2, zone.x1 - zone.x0 + 1)
    rh := Max(4, zone.yE - zone.yS + 1)
    startX := Min(rw - 1, Max(0, Round((zone.x1 - zone.x0) * 0.10)))
    hbm := OCR.CreateHBitmap(zone.x0, zone.yS, rw, rh, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return -1
    rect := Buffer(16, 0), bmd := Buffer(A_PtrSize = 8 ? 32 : 24, 0)
    NumPut("int", 0, "int", 0, "int", rw, "int", rh, rect, 0)
    if DllCall("gdiplus\GdipBitmapLockBits", "ptr", pBmp, "ptr", rect, "uint", 1, "int", 0x26200A, "ptr", bmd) {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
        return -1
    }
    try {
        stride := NumGet(bmd, 8, "int")
        scan0 := NumGet(bmd, 16, "ptr")
        rows := relaxed ? [0, Min(rh - 1, 1), rh // 2, Max(0, rh - 2), rh - 1] : [Min(rh - 1, 2), rh // 2, Max(0, rh - 3)]
        x := startX
        while (x < rw) {
            hits := 0
            for ry in rows {
                argb := NumGet(scan0 + ry * stride + x * 4, "uint")
                r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                if (r >= 218 && g >= 218 && b >= 218)
                    hits += 1
            }
            if (hits >= (relaxed ? 3 : 2))
                return (zone.x0 + x - zone.cx) / zone.cw
            x += 1
        }
        return -1
    } finally {
        DllCall("gdiplus\GdipBitmapUnlockBits", "ptr", pBmp, "ptr", bmd)
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
}

ReadCookieValue(ocrFn := 0) {
    global LastCookieCardText, LastCookieInfo
    LastCookieCardText := ""
    LastCookieInfo := 0
    hwnd := IsObject(ocrFn) ? 1 : BakeryHwnd()
    if !hwnd
        return -1
    cx := 0, cy := 0, cw := 1024, ch := 768
    if !IsObject(ocrFn) {
        try WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
        catch
            return -1
    }
    readBox := (tag, rx, ry, rw, rh, sc, pad) => IsObject(ocrFn)
        ? ocrFn.Call(tag, rx, ry, rw, rh, sc, pad)
        : OcrRectPadded(rx, ry, rw, rh, sc, pad)
    try {
        crx := Round(cx + cw * 0.685), cry := Round(cy + ch * 0.115)
        crw := Round(cw * 0.180), crh := Round(ch * 0.235)
        rowX := Round(cx + cw * 0.680), rowY := Round(cy + ch * 0.245)
        rowW := Round(cw * 0.180), rowH := Round(ch * 0.095)
        lx := Round(cx + cw * 0.742), lw := Round(cw * 0.122)

        rowTxt := Trim(RegExReplace(readBox("row", rowX, rowY, rowW, rowH, 2.5, 20), "[\r\n]+", " "))
        rowVal := ParseCookieValue(rowTxt, true)

        passes := [
            {name: "card25",  x: crx, y: cry, w: crw, h: crh, sc: 2.5, pad: 20},
            {name: "lines25", x: lx,  y: Round(cy + ch * 0.158), w: lw, h: Round(ch * 0.105), sc: 2.5, pad: 24},
            {name: "card35",  x: crx, y: cry, w: crw, h: crh, sc: 3.5, pad: 20}
        ]
        best3 := 0, dbg := "", allMulti := ""
        for p in passes {
            txt := readBox(p.name, p.x, p.y, p.w, p.h, p.sc, p.pad)
            flat := Trim(RegExReplace(txt, "[\r\n]+", " "))
            allMulti .= flat " "
            if (rowVal < 0) {
                vp := ParseCookieValue(txt, true)
                if (vp >= 0)
                    rowVal := vp
            }
            m := ParseCookieMultipliers(txt)
            if (m.cnt >= 3) {
                best3 := {name: p.name, val: m.val, vals: m.vals, txt: flat}
                break
            }
            if Cfg.trace
                dbg .= p.name "=[" flat "] "
        }

        fixes := []
        doughInfo := 0, shapeInfo := 0, bakeInfo := 0
        l1Txt := "", l2Txt := "", l3Txt := ""
        multVal := -1
        source := ""

        if best3 {
            source := best3.name
            cardText := best3.txt
            allCombined := Trim(best3.txt " " allMulti)
            doughInfo := DetectDoughFromText(allCombined)

            hasMissingCloseParenL1 := RegExMatch(best3.txt, "i)x\s*" best3.vals[1] "(?!\s*[,.'`"~]*\))") > 0
            hasTrailingDotParenL1 := RegExMatch(best3.txt, "i)x\s*" best3.vals[1] "\s*[.,']\s*\)") > 0
            isOddLargeL1 := (best3.vals[1] >= 100 && best3.vals[1] != 1000 && Mod(best3.vals[1], 10) != 0)
            isTruncThousandsHint := (best3.vals[1] < 100 && RegExMatch(allCombined, "i)[x×*#]\s*[til|]?\s*" best3.vals[1] "\s*[,.'\s]\s*[0oOqQdDa@]{2,3}") > 0)
            needL1Check := (best3.vals[1] <= 1) || isTruncThousandsHint || isOddLargeL1 || hasMissingCloseParenL1 || hasTrailingDotParenL1
                || (best3.name = "card35" && best3.vals[1] >= 100) || (doughInfo && best3.vals[1] != doughInfo.val)
                || (!doughInfo && best3.vals[1] >= 100)

            if needL1Check {
                l1Fix := -1, l1FixTxt := ""
                for scTry in [5.0, 4.5, 3.5] {
                    l1FixTxt := Trim(RegExReplace(readBox("L1_" scTry, lx, Round(cy + ch * 0.158), lw, Round(ch * 0.036), scTry, 24), "[\r\n]+", " "))
                    l1Fix := ParseSingleLineMultiplier(l1FixTxt)
                    dFix := DetectDoughFromText(l1FixTxt)
                    if (!doughInfo && dFix)
                        doughInfo := dFix
                    if (l1Fix > 0 && (!doughInfo || l1Fix >= doughInfo.val))
                        break
                }
                l1Txt := l1FixTxt
                if doughInfo {
                    isParenGlitchL1 := (l1Fix = 100 + doughInfo.val)
                        || (l1Fix >= 100 && Floor(l1Fix / 10) = doughInfo.val)
                        || (Mod(doughInfo.val, 10) = 0 && Mod(l1Fix, 10) != 0)
                    newL1 := (l1Fix >= doughInfo.val && !isParenGlitchL1) ? l1Fix : doughInfo.val
                    if (newL1 != best3.vals[1]) {
                        Stats.ocrFixes += 1
                        fixes.Push(Format("L1:{} {}->{}", doughInfo.name, best3.vals[1], newL1))
                        if Cfg.trace
                            LogLine(Format("TRACE CookieVal L1_dough({}) {} -> {} [{} | L1={}]", doughInfo.name, best3.vals[1], newL1, best3.txt, l1FixTxt))
                        try Webhook.Event("BakeryOcrNote", "Bakery: Dough value auto-corrected", Format("{} {} -> {} (from '{}').", doughInfo.name, best3.vals[1], newL1, l1FixTxt != "" ? l1FixTxt : best3.txt), 0x3498DB, false, 30)
                        best3.vals[1] := newL1
                        best3.val := Round(best3.vals[1] * best3.vals[2] * best3.vals[3])
                    }
                } else if (best3.vals[1] <= 1 || isTruncThousandsHint) {
                    if (l1Fix > 1) {
                        Stats.ocrFixes += 1
                        fixes.Push(Format("L1 {}->{}", best3.vals[1], l1Fix))
                        best3.vals[1] := l1Fix
                        best3.val := Round(best3.vals[1] * best3.vals[2] * best3.vals[3])
                    } else if (isTruncThousandsHint || l1Fix <= 0 || RegExMatch(l1FixTxt, "i)\d\s*[,.]?\s*[0oOqQdDa@]{2,3}")) {
                        LogLine(Format("SAFETY: Rejecting suspicious L1={} read [{} | L1={}] — treating as unreadable.", best3.vals[1], best3.txt, l1FixTxt))
                        LastCookieCardText := cardText
                        LastCookieInfo := {val: -1, rowVal: rowVal, multVal: -1, doughName: "", doughMult: best3.vals[1], shapeName: "", shapeMult: best3.vals[2], bakeName: "", bakeMult: best3.vals[3], cardText: cardText, source: source, fixes: "rejected L1=" best3.vals[1]}
                        return -1
                    }
                } else {
                    if (l1Fix > 0 && l1Fix != best3.vals[1]) {
                        isLeadingOneL1 := (best3.vals[1] = 100 + l1Fix)
                        isParenAsDigitL1 := (best3.vals[1] >= 100 && Floor(best3.vals[1] / 10) = l1Fix)
                        canFixDownL1 := (l1Fix < best3.vals[1] && (isLeadingOneL1 || isParenAsDigitL1 || isOddLargeL1 || hasMissingCloseParenL1 || best3.name = "card35" || hasTrailingDotParenL1))
                        canFixUpZeroL1 := (l1Fix > best3.vals[1] && Floor(l1Fix / 10) = best3.vals[1] && RegExMatch(l1FixTxt, "i)[x×*#]\s*[til|]?\s*(?:\d{1,3},\d{3}|\d[\d0oO]*)\s*[,.'`"~]*\)") > 0)
                        if (canFixDownL1 || canFixUpZeroL1) {
                            Stats.ocrFixes += 1
                            fixes.Push(Format("L1 {}->{}", best3.vals[1], l1Fix))
                            if Cfg.trace
                                LogLine(Format("TRACE CookieVal L1_fix {} -> {} (L1=[{}])", best3.vals[1], l1Fix, l1FixTxt))
                            try Webhook.Event("BakeryOcrNote", "Bakery: Dough value auto-corrected", Format("Corrected dough mult {} -> {} (from '{}').", best3.vals[1], l1Fix, l1FixTxt), 0x3498DB, false, 30)
                            best3.vals[1] := l1Fix
                            best3.val := Round(best3.vals[1] * best3.vals[2] * best3.vals[3])
                        }
                    } else if (l1Fix <= 0 && isOddLargeL1) {
                        if Cfg.trace
                            LogLine(Format("TRACE CookieVal reject suspect L1={} [{}]", best3.vals[1], best3.txt))
                        LastCookieCardText := cardText
                        LastCookieInfo := {val: -1, rowVal: rowVal, multVal: -1, doughName: "", doughMult: best3.vals[1], shapeName: "", shapeMult: best3.vals[2], bakeName: "", bakeMult: best3.vals[3], cardText: cardText, source: source, fixes: "rejected odd L1=" best3.vals[1]}
                        return -1
                    }
                }
            }

            shapeInfo := DetectShapeFromText(allCombined)
            hasMissingCloseParen := RegExMatch(best3.txt, "i)x\s*" best3.vals[2] "(?!\s*[,.'`"~]*\))") > 0
            hasTrailingDotParen := RegExMatch(best3.txt, "i)x\s*\d+\s*[.,']\s*\)") > 0
            hasCard35LeadingOne := (best3.name = "card35" && RegExMatch(best3.txt, "i)x\s*1\d{2}\s*[.,']\s*\)") > 0)
            hasSuspectL2 := (best3.name = "card35" || best3.vals[2] >= 100 || hasMissingCloseParen || RegExMatch(best3.txt, "i)x\s*1\d{2}\s*[.,']"))
                || (shapeInfo && best3.vals[2] < shapeInfo.val)

            l2Fix := -1, l2FixTxt := ""
            if hasSuspectL2 {
                for scTry in [5.0, 4.5, 3.5] {
                    l2FixTxt := Trim(RegExReplace(readBox("L2_" scTry, lx, Round(cy + ch * 0.191), lw, Round(ch * 0.037), scTry, 24), "[\r\n]+", " "))
                    l2Fix := ParseSingleLineMultiplier(l2FixTxt)
                    if (l2Fix > 0 && (!shapeInfo || l2Fix >= shapeInfo.val))
                        break
                }
                if (l2Fix <= 0 && !DetectShapeFromText(l2FixTxt)) {
                    tSc := Max(5.5, Min(8.0, Round(6560 / Max(400, cw), 1)))
                    trimTxt := Trim(RegExReplace(readBox("L2_trim", Round(cx + cw * 0.748), Round(cy + ch * 0.191), Round(cw * 0.106), Round(ch * 0.030), tSc, 24), "[\r\n]+", " "))
                    if (trimTxt != "") {
                        l2FixTxt := Trim(l2FixTxt " " trimTxt)
                        tVal := ParseSingleLineMultiplier(trimTxt)
                        if (tVal > 0)
                            l2Fix := tVal
                    }
                }
                l2Txt := l2FixTxt
                sFix := DetectShapeFromText(l2FixTxt)
                if (!shapeInfo && sFix)
                    shapeInfo := sFix

                if (l2Fix > 0 && l2Fix != best3.vals[2]) {
                    isLeadingOne := (best3.vals[2] = 100 + l2Fix)
                    isParenAsDigit := (best3.vals[2] >= 100 && Floor(best3.vals[2] / 10) = l2Fix)
                    hasConfirmedUpFix := (l2Fix > best3.vals[2] && hasMissingCloseParen && RegExMatch(l2FixTxt, "i)[x×*#]\s*[til|]?\s*" l2Fix "\s*[,.'`"~]*\)") > 0)
                    isShapeProtected := (shapeInfo && best3.vals[2] = shapeInfo.val)
                    canFixDown := (!isShapeProtected && l2Fix < best3.vals[2] && (isLeadingOne || isParenAsDigit || hasMissingCloseParen || best3.name = "card35" || hasTrailingDotParen))
                    if (canFixDown || hasConfirmedUpFix) {
                        Stats.ocrFixes += 1
                        fixes.Push(Format("L2 {}->{}", best3.vals[2], l2Fix))
                        if Cfg.trace
                            LogLine(Format("TRACE CookieVal L2_fix {} -> {} (L2=[{}])", best3.vals[2], l2Fix, l2FixTxt))
                        try Webhook.Event("BakeryOcrNote", "Bakery: OCR auto-corrected L2", Format("Corrected shape mult {} -> {} (from '{}').", best3.vals[2], l2Fix, l2FixTxt), 0x3498DB, false, 30)
                        best3.vals[2] := l2Fix
                        best3.val := Round(best3.vals[1] * best3.vals[2] * best3.vals[3])
                    }
                } else if (l2Fix <= 0 && !shapeInfo && (hasCard35LeadingOne || (best3.vals[2] >= 100 && Mod(best3.vals[2], 10) = 1 && hasMissingCloseParen))) {
                    if Cfg.trace
                        LogLine(Format("TRACE CookieVal reject suspect L2={} [{}]", best3.vals[2], best3.txt))
                    LastCookieCardText := cardText
                    LastCookieInfo := {val: -1, rowVal: rowVal, multVal: -1, doughName: IsObject(doughInfo) ? doughInfo.name : "", doughMult: best3.vals[1], shapeName: "", shapeMult: best3.vals[2], bakeName: "", bakeMult: best3.vals[3], cardText: cardText, source: source, fixes: "rejected suspect L2=" best3.vals[2]}
                    return -1
                } else if (shapeInfo && best3.vals[2] > shapeInfo.val) {
                    isParenGlitchL2 := (best3.vals[2] = 100 + shapeInfo.val)
                        || (best3.vals[2] >= 100 && Floor(best3.vals[2] / 10) = shapeInfo.val)
                        || (Mod(shapeInfo.val, 10) = 0 && Mod(best3.vals[2], 10) != 0)
                    if isParenGlitchL2 {
                        Stats.ocrFixes += 1
                        fixes.Push(Format("L2:{} {}->{}", shapeInfo.name, best3.vals[2], shapeInfo.val))
                        if Cfg.trace
                            LogLine(Format("TRACE CookieVal L2_shape_clamp {} {} -> {}", shapeInfo.name, best3.vals[2], shapeInfo.val))
                        best3.vals[2] := shapeInfo.val
                        best3.val := Round(best3.vals[1] * best3.vals[2] * best3.vals[3])
                    }
                }

                if (shapeInfo && best3.vals[2] < shapeInfo.val) {
                    l2NameConfirmed := (shapeInfo.val >= 100) || IsObject(DetectShapeFromText(l2FixTxt)) || (best3.vals[2] * 10 = shapeInfo.val)
                    if l2NameConfirmed {
                        isParenGlitchL2 := (l2Fix = 100 + shapeInfo.val)
                            || (l2Fix >= 100 && Floor(l2Fix / 10) = shapeInfo.val)
                            || (Mod(shapeInfo.val, 10) = 0 && Mod(l2Fix, 10) != 0)
                        newL2 := (l2Fix >= shapeInfo.val && !isParenGlitchL2) ? l2Fix : shapeInfo.val
                        Stats.ocrFixes += 1
                        fixes.Push(Format("L2:{} {}->{}", shapeInfo.name, best3.vals[2], newL2))
                        if Cfg.trace
                            LogLine(Format("TRACE CookieVal shape_upgrade {} {} -> {}{}", shapeInfo.name, best3.vals[2], newL2, (newL2 != shapeInfo.val) ? " (L2 OCR)" : " (fallback)"))
                        try Webhook.Event("BakeryOcrNote", "Bakery: Shape multiplier upgraded", Format("{} shape {} -> {}.", shapeInfo.name, best3.vals[2], newL2), 0x3498DB, false, 30)
                        best3.vals[2] := newL2
                        best3.val := Round(best3.vals[1] * best3.vals[2] * best3.vals[3])
                    }
                }
            }

            bakeInfo := DetectBakeFromText(allCombined)
            if (bakeInfo && Abs(best3.vals[3] - bakeInfo.val) > 0.001) {
                l3CheckTxt := Trim(RegExReplace(readBox("L3_5.0", lx, Round(cy + ch * 0.224), lw, Round(ch * 0.037), 5.0, 24), "[\r\n]+", " "))
                l3Txt := l3CheckTxt
                bFix := DetectBakeFromText(l3CheckTxt)
                if bFix
                    bakeInfo := bFix
                Stats.ocrFixes += 1
                fixes.Push(Format("L3:{} {}->{}", bakeInfo.name, best3.vals[3], bakeInfo.val))
                best3.vals[3] := bakeInfo.val
                best3.val := Round(best3.vals[1] * best3.vals[2] * best3.vals[3])
            }
            multVal := best3.val
            l1Val := best3.vals[1], l2Val := best3.vals[2], l3Val := best3.vals[3]
            if Cfg.trace
                LogLine("TRACE CookieVal " best3.name "_mult3=" best3.val " [" best3.txt "]")
        } else {
            source := "perline"
            l1Txt := Trim(RegExReplace(readBox("L1_5.0", lx, Round(cy + ch * 0.158), lw, Round(ch * 0.036), 5.0, 24), "[\r\n]+", " "))
            l2Txt := Trim(RegExReplace(readBox("L2_5.0", lx, Round(cy + ch * 0.191), lw, Round(ch * 0.037), 5.0, 24), "[\r\n]+", " "))
            l3Txt := Trim(RegExReplace(readBox("L3_5.0", lx, Round(cy + ch * 0.224), lw, Round(ch * 0.037), 5.0, 24), "[\r\n]+", " "))
            l1 := ParseSingleLineMultiplier(l1Txt)
            l2 := ParseSingleLineMultiplier(l2Txt)
            l3 := ParseSingleLineMultiplier(l3Txt)
            allTxt := Trim(allMulti l1Txt " " l2Txt " " l3Txt)
            cardText := Trim(l1Txt " | " l2Txt " | " l3Txt, " |")
            if (cardText = "")
                cardText := allTxt

            doughInfo := DetectDoughFromText(l1Txt)
            if !doughInfo
                doughInfo := DetectDoughFromText(allTxt)
            if doughInfo {
                isParenGlitchL1 := (l1 = 100 + doughInfo.val) || (l1 >= 100 && Floor(l1 / 10) = doughInfo.val) || (Mod(doughInfo.val, 10) = 0 && Mod(l1, 10) != 0)
                if (l1 <= 0 || l1 < doughInfo.val || isParenGlitchL1) {
                    prevL1 := l1
                    l1 := doughInfo.val
                    Stats.ocrFixes += 1
                    fixes.Push(Format("L1:{} {}->{}", doughInfo.name, prevL1, l1))
                    if Cfg.trace
                        LogLine(Format("TRACE CookieVal dough_fallback: {} -> x{}", doughInfo.name, l1))
                    try Webhook.Event("BakeryOcrNote", "Bakery: " doughInfo.name " x" FormatExactInt(l1) " detected", "Used dough name fallback -> x" FormatExactInt(l1) " multiplier.", 0x3498DB, false, 30)
                }
            }

            l2TrimTxt := ""
            if (l2 <= 0) {
                tSc := Max(5.5, Min(8.0, Round(6560 / Max(400, cw), 1)))
                tx := Round(cx + cw * 0.748), tw := Round(cw * 0.106)
                l2TrimTxt := Trim(RegExReplace(readBox("L2_trim", tx, Round(cy + ch * 0.191), tw, Round(ch * 0.030), tSc, 24), "[\r\n]+", " "))
                l2 := ParseSingleLineMultiplier(l2TrimTxt)
                if (l2 <= 0 && !DetectShapeFromText(l2TrimTxt)) {
                    l12TrimTxt := Trim(RegExReplace(readBox("L12_trim", tx, Round(cy + ch * 0.158), tw, Round(ch * 0.063), tSc, 24), "[\r\n]+", " "))
                    l2TrimTxt := Trim(l2TrimTxt " " l12TrimTxt)
                }
                if (l2TrimTxt != "") {
                    l2Txt := Trim(l2Txt " " l2TrimTxt)
                    allTxt := Trim(allTxt " " l2TrimTxt)
                    cardText := Trim(l1Txt " | " l2Txt " | " l3Txt, " |")
                }
            }
            shapeInfo := DetectShapeFromText(l2Txt)
            if !shapeInfo
                shapeInfo := DetectShapeFromText(allTxt)
            if shapeInfo {
                isParenGlitchL2 := (l2 = 100 + shapeInfo.val) || (l2 >= 100 && Floor(l2 / 10) = shapeInfo.val) || (Mod(shapeInfo.val, 10) = 0 && Mod(l2, 10) != 0)
                if (l2 <= 0 || l2 < shapeInfo.val || isParenGlitchL2) {
                    prevL2 := l2
                    l2 := shapeInfo.val
                    Stats.ocrFixes += 1
                    fixes.Push(Format("L2:{} {}->{}", shapeInfo.name, prevL2, l2))
                    if Cfg.trace
                        LogLine(Format("TRACE CookieVal shape_fallback: {} -> x{}", shapeInfo.name, l2))
                    try Webhook.Event("BakeryOcrNote", "Bakery: " shapeInfo.name " detected", Format("Used name fallback -> x{} multiplier.", l2), 0x3498DB, false, 30)
                }
            }

            bakeInfo := DetectBakeFromText(l3Txt)
            if !bakeInfo
                bakeInfo := DetectBakeFromText(allTxt)
            if (l1 > 0 && l2 > 0 && l3 <= 0) {
                if RegExMatch(allTxt, "i)(?:p[e3]rf[e3]ct?|bak[e3]d|b[uv]rnt|raw)\s*(?:\(|[\s'`"~])?[•·,.'`"~-]?\s*[x×*#]\s*[til|]?\s*(\d{1,3}(?:,\d{3})+(?:\.\d+)?|[\d0oO]+\.\d+|\d[\d0oO]*|[1lI|](?=\s*[,.'`"~]*\)))", &l3m)
                    l3 := ParseMultiplierNumber(l3m[1])
                else if bakeInfo {
                    l3 := bakeInfo.val
                    Stats.ocrFixes += 1
                    fixes.Push("L3:" bakeInfo.name)
                    if Cfg.trace
                        LogLine("TRACE CookieVal bake_fallback: " bakeInfo.name " -> x" bakeInfo.val)
                } else if (!IsObject(ocrFn) && !RegExMatch(allTxt, "i)(?:p[e3]rf[e3]c|raw|bak[e3]d)") && IsBurntBakeLine(Round(cx + cw * 0.748), Round(cy + ch * 0.224), Round(cw * 0.106), Round(ch * 0.032))) {
                    l3 := 0.15
                    bakeInfo := {name: "Burnt", val: 0.15}
                    Stats.ocrFixes += 1
                    fixes.Push("L3:Burnt(color)")
                    if Cfg.trace
                        LogLine("TRACE CookieVal bake_color_fallback: Burnt -> x0.15")
                } else if (!IsObject(ocrFn) && !RegExMatch(allTxt, "i)(?:p[e3]rf[e3]c|raw|bak[e3]d|b[uv]rnt)") && IsUnbakedBakeLine(Round(cx + cw * 0.748), Round(cy + ch * 0.224), Round(cw * 0.106), Round(ch * 0.032))) {
                    l3 := 1
                    bakeInfo := {name: "Unbaked (???)", val: 1}
                    Stats.ocrFixes += 1
                    fixes.Push("L3:???(color)")
                    if Cfg.trace
                        LogLine("TRACE CookieVal bake_color_fallback: Unbaked (???) -> x1")
                }
            } else if (bakeInfo && l3 > 0 && Abs(l3 - bakeInfo.val) > 0.001) {
                fixes.Push(Format("L3:{} {}->{}", bakeInfo.name, l3, bakeInfo.val))
                l3 := bakeInfo.val
            }
            l1Val := l1, l2Val := l2, l3Val := l3
            if (l1 > 0 && l2 > 0 && l3 > 0) {
                multVal := Round(l1 * l2 * l3)
                if Cfg.trace
                    LogLine(Format("TRACE CookieVal perline_mult3={} [{} | {} | {}]", multVal, l1Txt, l2Txt, l3Txt))
            }
        }

        finalVal := -1
        if ((multVal >= 0 && rowVal >= 0 && multVal != rowVal) || (multVal < 0 && rowVal >= 1000) || (!doughInfo && rowVal >= 5000)) {
            rowHiTxt := Trim(RegExReplace(readBox("row45", rowX, rowY, rowW, rowH, 4.5, 24), "[\r\n]+", " "))
            rowHi := ParseCookieValue(rowHiTxt, true)
            if (rowHi >= 0) {
                if (rowHi = multVal || (rowHi > rowVal && Floor(rowHi / 10) = rowVal)) {
                    fixes.Push(Format("row4.5:{}->{}", rowVal, rowHi))
                    rowVal := rowHi
                }
            }
        }

        if (multVal >= 0 && (rowVal < 0 || rowVal = multVal)) {
            finalVal := multVal
        } else if (multVal >= 0 && rowVal >= 0 && multVal != rowVal) {
            tableProd := (doughInfo && shapeInfo && bakeInfo) ? Round(doughInfo.val * shapeInfo.val * bakeInfo.val) : -1
            if (tableProd > 0 && multVal = tableProd) {
                fixes.Push(Format("row_mismatch({}!=mult {})", rowVal, multVal))
                LogLine(Format("OCR CROSS-CHECK: Total Value row ({}) disagreed with verified table product ({}) — using {}.", rowVal, multVal, multVal))
                finalVal := multVal
            } else if (tableProd > 0 && rowVal = tableProd) {
                fixes.Push(Format("mult_mismatch({}!=row {})", multVal, rowVal))
                LogLine(Format("OCR CROSS-CHECK: Multipliers ({}) disagreed with table-confirmed Total Value ({}) — using {}.", multVal, rowVal, rowVal))
                finalVal := rowVal
            } else if (!doughInfo && shapeInfo && bakeInfo && rowVal > multVal && Mod(rowVal, shapeInfo.val * bakeInfo.val) = 0) {
                fixes.Push(Format("row_higher({}>{})", rowVal, multVal))
                finalVal := rowVal
            } else if (!doughInfo && shapeInfo && bakeInfo && multVal > rowVal && Floor(multVal / 10) = rowVal && l1Txt != "") {
                fixes.Push(Format("l1_zero_recov({}>{})", multVal, rowVal))
                finalVal := multVal
            } else if (Max(multVal, rowVal) >= Cfg.minVipValue && !Cfg.sellUnreadable) {
                LogLine(Format("SAFETY: Unresolved OCR conflict between Total Value ({}) and Multipliers ({}) — treating as unreadable.", rowVal, multVal))
                fixes.Push(Format("conflict(row={},mult={})", rowVal, multVal))
                finalVal := -1
            } else {
                fixes.Push(Format("row!=mult({} vs {})", rowVal, multVal))
                finalVal := multVal
            }
        } else if (rowVal >= 0) {
            source := (source != "" ? source "+" : "") "row"
            tableProd := (doughInfo && shapeInfo && bakeInfo) ? Round(doughInfo.val * shapeInfo.val * bakeInfo.val) : -1
            if (tableProd > 0 && tableProd != rowVal) {
                fixes.Push(Format("row_override({}->{})", rowVal, tableProd))
                finalVal := tableProd
            } else {
                finalVal := rowVal
            }
            if (cardText = "")
                cardText := rowTxt
        }

        doughLabel := IsObject(doughInfo) ? doughInfo.name : ExtractUnlistedDoughName(l1Txt != "" ? l1Txt : cardText)
        shapeLabel := IsObject(shapeInfo) ? shapeInfo.name : ""
        bakeLabel := IsObject(bakeInfo) ? bakeInfo.name : ""
        fixStr := ""
        for idx, fx in fixes
            fixStr .= (idx > 1 ? ", " : "") fx
        if (cardText = "" && rowTxt != "")
            cardText := rowTxt
        LastCookieCardText := cardText
        LastCookieInfo := {
            val: finalVal,
            rowVal: rowVal,
            multVal: multVal,
            doughName: doughLabel,
            doughMult: IsObject(doughInfo) ? doughInfo.val : (IsSet(l1Val) && l1Val > 0 ? l1Val : 0),
            shapeName: shapeLabel,
            shapeMult: IsObject(shapeInfo) ? shapeInfo.val : (IsSet(l2Val) && l2Val > 0 ? l2Val : 0),
            bakeName: bakeLabel,
            bakeMult: IsObject(bakeInfo) ? bakeInfo.val : (IsSet(l3Val) && l3Val > 0 ? l3Val : 0),
            cardText: cardText,
            source: source,
            fixes: fixStr
        }

        if (finalVal >= 0)
            return finalVal

        LogLine(Format("CookieVal unreadable: row=[{}] {} perline=[{} | {} | {}]", rowTxt, dbg, l1Txt, l2Txt, l3Txt))
        if (Cfg.trace && !IsObject(ocrFn)) {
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

IsUnbakedBakeLine(rx, ry, rw, rh) {
    if (rw < 8 || rh < 4 || !EnsureGdip())
        return false
    hbm := OCR.CreateHBitmap(rx, ry, rw, rh, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return false
    try {
        return IsUnbakedBakeLineBitmap(pBmp, rw, rh)
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
}

IsUnbakedBakeLineBitmap(pBmp, bw, bh) {
    rect := Buffer(16, 0), bmd := Buffer(32, 0)
    NumPut("int", 0, "int", 0, "int", bw, "int", bh, rect)
    if DllCall("gdiplus\GdipBitmapLockBits", "ptr", pBmp, "ptr", rect, "uint", 1, "int", 0x26200A, "ptr", bmd)
        return false
    tot := 0, grn := 0, red := 0, blu := 0, brn := 0, blk := 0, gry := 0, leftInk := 0, rightInk := 0
    mid := bw // 2
    try {
        stride := NumGet(bmd, 8, "int")
        scan0 := NumGet(bmd, 16, "ptr")
        loop bh {
            row := scan0 + (A_Index - 1) * stride
            loop bw {
                lx := A_Index - 1
                off := row + lx * 4
                bC := NumGet(off, 0, "uchar"), gC := NumGet(off, 1, "uchar"), rC := NumGet(off, 2, "uchar")
                tot += 1
                if (rC >= 235 && gC >= 220 && bC >= 180)
                    continue
                if (lx < mid)
                    leftInk += 1
                else
                    rightInk += 1
                if (gC >= 160 && gC - rC >= 35 && gC - bC >= 35)
                    grn += 1
                else if (rC >= 180 && rC - gC >= 50)
                    red += 1
                else if (bC >= 170 && bC - rC >= 40)
                    blu += 1
                else if (rC <= 50 && gC <= 50 && bC <= 50)
                    blk += 1
                else if (Abs(rC - gC) <= 22 && Abs(gC - bC) <= 22 && rC >= 80 && rC <= 230)
                    gry += 1
                else if (rC >= 55 && rC <= 165 && gC >= 40 && gC <= 145 && bC >= 30 && bC <= 130 && rC >= bC && rC - bC <= 55)
                    brn += 1
            }
        }
    } finally {
        DllCall("gdiplus\GdipBitmapUnlockBits", "ptr", pBmp, "ptr", bmd)
    }
    return tot > 0
        && (grn / tot) < 0.015 && (red / tot) < 0.03 && (blu / tot) < 0.03
        && (brn / tot) < 0.025 && (blk / tot) < 0.045
        && (gry / tot) >= 0.045 && (leftInk / tot) < 0.08 && (rightInk / tot) >= 0.06
}

IsCookieCardUnbaked() {
    hwnd := BakeryHwnd()
    if !hwnd || !IsCurrentCookieVisible()
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
        rx := Round(cx + cw * 0.748), ry := Round(cy + ch * 0.224)
        rw := Round(cw * 0.106), rh := Round(ch * 0.032)
        if !IsUnbakedBakeLine(rx, ry, rw, rh)
            return false
        sc := Max(5.5, Min(8.0, Round(6560 / Max(400, cw), 1)))
        l3Txt := Trim(RegExReplace(OcrRectPadded(rx, ry, rw, rh, sc, 24), "[\r\n]+", " "))
        return !RegExMatch(l3Txt, "i)(?:p[e3]rf[e3]c|bak[e3]d|b[uv]rnt|raw)")
    }
    return false
}

CookieLineStats(rx, ry, rw, rh) {
    if (rw < 8 || rh < 4 || !EnsureGdip())
        return 0
    hbm := OCR.CreateHBitmap(rx, ry, rw, rh, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return 0
    try {
        return CookieLineStatsBitmap(pBmp, rw, rh)
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
}

CookieLineStatsBitmap(pBmp, bw, bh) {
    rect := Buffer(16, 0), bmd := Buffer(32, 0)
    NumPut("int", 0, "int", 0, "int", bw, "int", bh, rect)
    if DllCall("gdiplus\GdipBitmapLockBits", "ptr", pBmp, "ptr", rect, "uint", 1, "int", 0x26200A, "ptr", bmd)
        return 0
    tot := 0, grn := 0, red := 0, blu := 0, brn := 0, blk := 0, gry := 0, leftInk := 0, rightInk := 0
    mid := bw // 2
    try {
        stride := NumGet(bmd, 8, "int")
        scan0 := NumGet(bmd, 16, "ptr")
        loop bh {
            row := scan0 + (A_Index - 1) * stride
            loop bw {
                lx := A_Index - 1
                off := row + lx * 4
                bC := NumGet(off, 0, "uchar"), gC := NumGet(off, 1, "uchar"), rC := NumGet(off, 2, "uchar")
                tot += 1
                if (rC >= 235 && gC >= 220 && bC >= 180)
                    continue
                if (lx < mid)
                    leftInk += 1
                else
                    rightInk += 1
                if (gC >= 160 && gC - rC >= 35 && gC - bC >= 35)
                    grn += 1
                else if (rC >= 180 && rC - gC >= 50)
                    red += 1
                else if (bC >= 170 && bC - rC >= 40)
                    blu += 1
                else if (rC <= 50 && gC <= 50 && bC <= 50)
                    blk += 1
                else if (Abs(rC - gC) <= 22 && Abs(gC - bC) <= 22 && rC >= 80 && rC <= 230)
                    gry += 1
                else if (rC >= 55 && rC <= 165 && gC >= 40 && gC <= 145 && bC >= 30 && bC <= 130 && rC >= bC && rC - bC <= 55)
                    brn += 1
            }
        }
    } finally {
        DllCall("gdiplus\GdipBitmapUnlockBits", "ptr", pBmp, "ptr", bmd)
    }
    if (tot <= 0)
        return 0
    return {l: leftInk / tot, r: rightInk / tot, grn: grn / tot, red: red / tot, blu: blu / tot, blk: blk / tot, gry: gry / tot, brn: brn / tot}
}

IsQuestionLineStats(s, minGry := 0.045) {
    return IsObject(s)
        && s.grn < 0.015 && s.red < 0.03 && s.blu < 0.03
        && s.brn < 0.025 && s.blk < 0.045
        && s.gry >= minGry && s.l < 0.08 && s.r >= 0.06
}

ClassifyCookieStageStats(s2, s3) {
    if (!IsObject(s2) || !IsObject(s3))
        return "unknown"
    l2IsQ := IsQuestionLineStats(s2, 0.040)
    l3IsQ := IsQuestionLineStats(s3, 0.045)
    l2HasShape := (s2.blu >= 0.04 || s2.l >= 0.08) && s2.l <= 0.45 && s2.r <= 0.45
    l3HasBake := !l3IsQ && (s3.grn >= 0.04 || s3.red >= 0.05 || (s3.brn >= 0.045 && s3.blk >= 0.045) || (s3.l >= 0.10 && s3.r >= 0.10)) && s3.l <= 0.45 && s3.r <= 0.45 && s3.blu < 0.10
    if (l2IsQ && l3IsQ)
        return "cutter"
    if (l2HasShape && l3IsQ)
        return "oven"
    if (l2HasShape && l3HasBake)
        return "decor_or_shelf"
    return "unknown"
}

ReadCookieStage(assumeVisible := false) {
    hwnd := BakeryHwnd()
    if !hwnd
        return "unknown"
    if (!assumeVisible && !IsCurrentCookieVisible())
        return "none"
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
        s2 := CookieLineStats(Round(cx + cw * 0.748), Round(cy + ch * 0.191), Round(cw * 0.106), Round(ch * 0.030))
        s3 := CookieLineStats(Round(cx + cw * 0.748), Round(cy + ch * 0.224), Round(cw * 0.106), Round(ch * 0.032))
        return ClassifyCookieStageStats(s2, s3)
    }
    return "unknown"
}

DetectRareDoughHint(text) {
    s := Trim(RegExReplace(String(text), "[\r\n]+", " "))
    if (s = "")
        return ""
    if (IsStarlightDoughText(s) || RegExMatch(s, "i)(?:\(|[\s'`"~])[•·,.'`"~-]?\s*[x×*#]\s*(?:[til|](?=\s*[\d0oO]))?(1[,.\s]?[0oO]{3})(?!\d)"))
        return "Starlight"
    if (IsEnchantedDoughText(s) || RegExMatch(s, "i)(?:\(|[\s'`"~])[•·,.'`"~-]?\s*[x×*#]\s*(?:[til|](?=\s*[\d0oO]))?(3[0oO]{2})(?![\d0oO])"))
        return "Enchanted"
    return ""
}

ReadPreOvenDevPriority() {
    if (!Cfg.waitForDev || Cfg.minDevValue <= 0)
        return ""
    hwnd := BakeryHwnd()
    if !hwnd
        return ""
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
        sc := Max(5.5, Min(8.0, Round(6560 / Max(400, cw), 1)))
        l1Txt := Trim(RegExReplace(OcrRectPadded(Round(cx + cw * 0.748), Round(cy + ch * 0.153), Round(cw * 0.106), Round(ch * 0.042), sc, 24), "[\r\n]+", " "))
        dInfo := ResolvePreOvenDough(l1Txt)
        dVal := dInfo ? dInfo.val : ParseSingleLineMultiplier(l1Txt)
        if (dVal <= 0) {
            l1Txt2 := Trim(RegExReplace(OcrRectPadded(Round(cx + cw * 0.742), Round(cy + ch * 0.158), Round(cw * 0.122), Round(ch * 0.036), 4.5, 24), "[\r\n]+", " "))
            dInfo2 := ResolvePreOvenDough(l1Txt2)
            dVal2 := dInfo2 ? dInfo2.val : ParseSingleLineMultiplier(l1Txt2)
            if (dVal2 > 0) {
                l1Txt := l1Txt2
                dInfo := dInfo2
                dVal := dVal2
            }
        }
        if (dVal <= 0)
            return ""
        if (Round(dVal * 3000 * 2) < Cfg.minDevValue)
            return ""

        l2Txt := Trim(RegExReplace(OcrRectPadded(Round(cx + cw * 0.742), Round(cy + ch * 0.191), Round(cw * 0.122), Round(ch * 0.037), 4.5, 24), "[\r\n]+", " "))
        sInfo := DetectShapeFromText(l2Txt)
        if (!sInfo && InStr(l2Txt, "?"))
            return ""
        sVal := sInfo ? sInfo.val : ParseSingleLineMultiplier(l2Txt)
        if (sVal <= 0) {
            l2Txt2 := Trim(RegExReplace(OcrRectPadded(Round(cx + cw * 0.748), Round(cy + ch * 0.191), Round(cw * 0.106), Round(ch * 0.038), sc, 24), "[\r\n]+", " "))
            sInfo2 := DetectShapeFromText(l2Txt2)
            if (!sInfo2 && InStr(l2Txt2, "?"))
                return ""
            sVal2 := sInfo2 ? sInfo2.val : ParseSingleLineMultiplier(l2Txt2)
            if (sVal2 > 0) {
                l2Txt := l2Txt2
                sInfo := sInfo2
                sVal := sVal2
            }
        }
        if (sVal <= 0)
            return ""

        projVal := Round(dVal * sVal * 2)
        unlistedD := ExtractUnlistedDoughName(l1Txt)
        dName := dInfo ? dInfo.name : (unlistedD != "" ? unlistedD : "Dough")
        sName := sInfo ? sInfo.name : "Shape"
        if (projVal >= Cfg.minDevValue) {
            summary := Format("{} (x{}) + {} (x{}) -> ~{} w/ Perfect", dName, dVal, sName, sVal, FormatValue(projVal))
            if Cfg.trace
                LogLine(Format("TRACE PreOvenDevPriority={} [L1='{}' | L2='{}']", summary, l1Txt, l2Txt))
            return summary
        }
        if Cfg.trace
            LogLine(Format("TRACE PreOvenSkipNonDev: {} (x{}) + {} (x{}) -> {} < Dev {}", dName, dVal, sName, sVal, FormatValue(projVal), FormatValue(Cfg.minDevValue)))
    }
    return ""
}

ResolvePreOvenDough(txt) {
    d := DetectDoughFromText(txt)
    if d
        return d
    h := DetectRareDoughHint(txt)
    if (h = "Starlight")
        return {name: "Starlight", val: 1000, confirmed: true}
    if (h = "Enchanted")
        return {name: "Enchanted", val: 300, confirmed: true}
    return 0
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
    return RegExMatch(String(text), "i)(?:g[il1t'`,.`"]?n[gq0o][e3o•·\?]?[ro]b[ro][e3o0][ao0][od]|b[rot][e3o0][ao0][od])\s*h[o0e3c][uv][st\x22\x27]?[e3o0qa]?") > 0
}

DetectShapeFromText(text) {
    s := RegExReplace(String(text), "i)st[ao]r\s*l[il1!|]g?h?t", " ")
    if (IsGingerbreadHouseText(s) || RegExMatch(s, "i)\bh[o0][uv][st][e3o0qa]\b|h[o0][uv]'?[q0o]\s*\("))
        return {name: "Gingerbread House", val: 150, confirmed: true}
    if RegExMatch(s, "i)t[uv]t[e3o][l1!|]")
        return {name: "Tutel", val: 3000, confirmed: true}
    if RegExMatch(s, "i)\bs[ao]nt[aoe]\b")
        return {name: "Santa", val: 500, confirmed: true}
    if RegExMatch(s, "i)chr[il1]st?m[ao]s(?:\s*tr[e3o]{2})?|\btr[e3]{2}\b")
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

DetectDoughFromText(text) {
    s := String(text)
    if IsStarlightDoughText(s)
        return {name: "Starlight", val: 1000, confirmed: true}
    if IsEnchantedDoughText(s)
        return {name: "Enchanted", val: 300, confirmed: true}
    if RegExMatch(s, "i)g[o0][l1]d[e3o]n\s*h[o0]n[e3]y|\bh[o0]n[e3]y\b")
        return {name: "Golden Honey", val: 100, confirmed: true}
    if RegExMatch(s, "i)\bfr[o0]z[e3]n\b")
        return {name: "Frozen", val: 25, confirmed: true}
    if RegExMatch(s, "i)\b[cg][aoe3][ro][ao]m[e3][l1]\b")
        return {name: "Caramel", val: 12, confirmed: true}
    if RegExMatch(s, "i)p[e3]{1,2}p[e3qpg]*[ro]?m[il1!][nu][tl1]|p[e3]pp\s*int")
        return {name: "Peppermint", val: 5, confirmed: true}
    return 0
}

ExtractUnlistedDoughName(text) {
    s := Trim(RegExReplace(String(text), "i)current\s*cookie", " "))
    if RegExMatch(s, "i)^[^A-Za-z]*([A-Za-z]{3,16}(?:\s+[A-Za-z]{3,12})?)\s*[\(\[x×*#]", &m) {
        cand := Trim(m[1])
        if (!DetectShapeFromText(cand) && !DetectBakeFromText(cand))
            return cand
    }
    return ""
}

DetectBakeFromText(text) {
    s := String(text)
    if RegExMatch(s, "i)\bp[e3]rf[e3]ct?\b")
        return {name: "Perfect", val: 2}
    if RegExMatch(s, "i)\bb[uv]rnt\b")
        return {name: "Burnt", val: 0.15}
    if RegExMatch(s, "i)\braw\b")
        return {name: "Raw", val: 0.3}
    if RegExMatch(s, "i)\bbak[e3]d\b")
        return {name: "Baked", val: 1}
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
    else if RegExMatch(s, "i)^[\d0oO,]+(?:\.[\d0oO]+)?$")
        s := RegExReplace(StrReplace(StrReplace(s, ",", ""), " ", ""), "i)o", "0")
    else
        s := StrReplace(StrReplace(s, ",", ""), " ", "")
    return IsNumber(s) ? Number(s) : -1
}

ParseCookieMultipliers(text) {
    s := RegExReplace(String(text), "[\r\n]+", " ")
    pos := 1, prod := 1.0, cnt := 0, vals := []
    pat := "i)(?:\(|[\s'`"~])[•·,.'`"~-]?\s*[x×*#]\s*(?:[til|](?=\s*[\d0oO])|[•·,.'`"~-])?\s*(\d{1,3}(?:,\d{3})+(?:\.\d+)?|\d{1,3}[,.\s][0oO]{3}(?!\d)|\d{1,3}\.\d{3}(?!\d)|[\d0oO]+\.\d+|\d[\d0oO]*|[lI|](?=\s*[,.'`"~]*\)))\s*[,.'`"~]*\)?"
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
    if RegExMatch(s, "i)(?:\(|[\s'`"~])[•·,.'`"~-]?\s*[x×*#]\s*(?:[til|](?=\s*[\d0oO])|[•·,.'`"~-])?\s*(\d{1,3}(?:,\d{3})+(?:\.\d+)?|\d{1,3}[,.\s][0oO]{3}(?!\d)|\d{1,3}\.\d{3}(?!\d)|[\d0oO]+\.\d+|\d[\d0oO]*|[lI|](?=\s*[,.'`"~]*\)))\s*[,.'`"~]*\)?", &m) {
        n := ParseMultiplierNumber(m[1])
        if (n > 0)
            return n
    }
    if RegExMatch(s, "i)[('`"~\[\{]\s*[•·,.'`"~-]?\s*(\d{1,3}(?:,\d{3})+(?:\.\d+)?|\d{1,3}[,.\s][0oO]{3}(?!\d)|\d{1,3}\.\d{3}(?!\d)|[\d0oO]+\.\d+|\d[\d0oO]{0,2})\s*[,.'`"~]*\)?\s*$", &m) {
        n := ParseMultiplierNumber(m[1])
        if (n > 0)
            return n
    }
    return -1
}

ParseCookieValue(text, requireLabel := false) {
    s := StrReplace(String(text), "`r", "`n")
    target := s
    if RegExMatch(s, "i)total\s*value[:\s]*(.*)$", &lm)
        target := lm[1]
    else if RegExMatch(s, "i)value[:\s]*(.*)$", &lm)
        target := lm[1]
    else if requireLabel
        return -1
    best := -1
    pos := 1
    while RegExMatch(target, "i)(\d{1,3}(?:\.[\d0oO]{3})+(?![\dA-Za-z])|\d[\d0oO,]*(?:\.[\d0oO]+)?(?![A-Za-z]))\s*([KMBT])?(?![A-Za-z])", &m, pos) {
        numStr := RegExReplace(m[1], "i)o", "0")
        suf := StrUpper(m[2])
        if (suf = "" && RegExMatch(numStr, "^\d{1,3}(?:\.\d{3})+$"))
            numStr := StrReplace(numStr, ".", "")
        else
            numStr := StrReplace(numStr, ",", "")
        if IsNumber(numStr) {
            n := Number(numStr)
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

FormatExactInt(v) {
    return RegExReplace(String(Round(v)), "(\d)(?=(\d{3})+$)", "$1,")
}

FormatMultToken(m) {
    if (m >= 1000)
        return FormatExactInt(m)
    if (Abs(m - Round(m)) < 0.001)
        return String(Round(m))
    return RTrim(RTrim(Format("{:.2f}", m), "0"), ".")
}

CookieDescSummary(info) {
    if !IsObject(info)
        return ""
    parts := []
    for item in [[info.doughName, info.doughMult], [info.shapeName, info.shapeMult], [info.bakeName, info.bakeMult]] {
        nm := item[1], mt := item[2]
        if (nm != "" && mt > 0)
            parts.Push(nm " (x" FormatMultToken(mt) ")")
        else if (nm != "")
            parts.Push(nm)
        else if (mt > 0)
            parts.Push("(x" FormatMultToken(mt) ")")
    }
    if parts.Length {
        out := ""
        for idx, p in parts
            out .= (idx > 1 ? " · " : "") p
        return out
    }
    return info.cardText != "" ? SubStr(info.cardText, 1, 140) : ""
}

SendCookieWebhook(val, actionText, color, info := 0) {
    try {
        if !Webhook.HasSaved() || !Webhook.On("BakeryCookie")
            return
        summary := CookieDescSummary(info)
        valSh := (val >= 0) ? FormatValue(val) : "unreadable"
        valExact := (val >= 0) ? Format("{} ({})", valSh, FormatExactInt(val)) : "unreadable"
        namePart := IsObject(info) ? Trim((info.doughName != "" ? info.doughName " " : "") (info.shapeName != "" ? info.shapeName : "")) : ""
        if (IsObject(info) && info.bakeName != "")
            namePart .= (namePart != "" ? " " : "") "(" info.bakeName ")"
        title := (namePart != "") ? Format("Bakery: {} [{}]", namePart, valSh) : Format("Bakery: Cookie ready [{}]", valSh)

        desc := "Cookie: " (summary != "" ? summary : "not recognized") "`n"
            . "Valued as: " valExact " -> " actionText
        if IsObject(info) {
            if (info.rowVal >= 0 && info.multVal >= 0 && info.rowVal != info.multVal)
                desc .= Format("`nOCR Check: Total Value={} | Multipliers={}", FormatExactInt(info.rowVal), FormatExactInt(info.multVal))
            else if (info.rowVal >= 0)
                desc .= Format("`nTotal Value OCR: {}", FormatExactInt(info.rowVal))
            if (info.fixes != "")
                desc .= "`nOCR Fixes: " info.fixes
            if (info.cardText != "")
                desc .= "`nCard OCR: " SubStr(info.cardText, 1, 220)
        }
        Webhook.Event("BakeryCookie", title, desc, color, true, 0)
    } catch {
    }
}

WaitForCustomer(maxWaitMs, devOnly := false, valLabel := "", &skippedOut := 0, waitT0 := 0, &roleToastOut := "", &bakeryHwnd := 0) {
    global Stats
    roleToastOut := ""
    keepAliveIntervalMs := 540000
    staleGuardFallbackMs := 600000
    if (!bakeryHwnd || !WinExist("ahk_id " bakeryHwnd))
        bakeryHwnd := BakeryHwnd()
    tEnd := maxWaitMs > 0 ? A_TickCount + maxWaitMs : 0
    boothT0 := A_TickCount
    lastSeenGuardKA := ScriptRunner.LastKeepAliveUtc()
    guardAgeMs := lastSeenGuardKA > 0 ? Max(0, (ScriptRunner.NowUtc() - lastSeenGuardKA) * 1000) : 0
    lastJumpTick := A_TickCount - Min(guardAgeMs, keepAliveIntervalMs - 15000)
    lastJumpFailTick := 0
    lastBusySyncTick := 0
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
        if (A_TickCount - lastBusySyncTick >= 5000) {
            lastBusySyncTick := A_TickCount
            ScriptRunner.SetScriptBusy("bakery", false, 0)
        }
        if (!bakeryHwnd || !WinExist("ahk_id " bakeryHwnd))
            bakeryHwnd := BakeryHwnd()
        if (bakeryHwnd && CheckRobloxRestart(bakeryHwnd))
            return "restarted"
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
            lastJumpFailTick := 0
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
        guardStale := guardRunning && ((sinceJumpMs >= staleGuardFallbackMs) || (lastSeenGuardKA > 0 && (ScriptRunner.NowUtc() - lastSeenGuardKA) >= 630))
        needJump := (!guardRunning && sinceJumpMs >= keepAliveIntervalMs) || guardStale
        if (!guardActive && needJump && (A_TickCount - lastJumpFailTick >= 10000)) {
            jumpTxt := ""
            didJump := false
            jumpRole := DoSelfKeepAliveJump(&bakeryHwnd, devOnly, guardRunning, &jumpTxt, &didJump)
            if didJump {
                lastJumpTick := A_TickCount
                lastJumpFailTick := 0
            } else {
                lastJumpFailTick := A_TickCount
            }
            if (jumpRole = "dev" || (jumpRole = "vip" && !devOnly)) {
                roleToastOut := jumpTxt
                return jumpRole
            }
        }
        Sleep 200
    }
    return ""
}

DoSelfKeepAliveJump(&hwnd, devOnly, guardRunning, &roleToastOut := "", &didJump := false) {
    roleToastOut := ""
    didJump := false
    if (!hwnd || !WinExist("ahk_id " hwnd))
        hwnd := BakeryHwnd()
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
    Loop 2 {
        try {
            if (WinGetMinMax("ahk_id " hwnd) = -1)
                WinRestore "ahk_id " hwnd
            if (A_Index = 2)
                SendEvent "{Alt}"
            WinActivate "ahk_id " hwnd
            focused := WinWaitActive("ahk_id " hwnd, , 1.5)
        }
        if focused
            break
        Sleep 150
    }
    if !focused {
        LogLine("WARNING: Could not focus Bakery window for anti-AFK jump — retrying in 10s.")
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
        didJump := true
    } finally {
        SendEvent "{Space up}"
    }
    Sleep 120
    if (prevActive && prevActive != hwnd && WinExist("ahk_id " prevActive))
        try WinActivate "ahk_id " prevActive
    LogLine(guardRunning ? "Anti-AFK jump sent (Session Guard deferred/stale — safe Dev-wait self-jump; next in 10m)." : "Anti-AFK jump sent (Session Guard inactive; next in 9m).")
    return ""
}

DetectCustomerToastRole(&matchedTxt := "", targetHwnd := 0, forcePrint := false) {
    static lastTraceTick := 0
    matchedTxt := ""
    hwnd := (targetHwnd && WinExist("ahk_id " targetHwnd)) ? targetHwnd : BakeryHwnd()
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

HandleLeftoverCookieAtDough() {
    global Stats
    stage := ReadCookieStage()
    if (stage = "cutter") {
        LogLine("Cookie card shows dough + ??? — continuing straight to Cookie Cutter.")
        return 2
    }
    if (stage = "oven") {
        LogLine("Cookie card shows dough + shape + ??? — skipping Cutter, routing straight to Oven.")
        return 3
    }
    val := ReadCookieValue()
    if (val < 0) {
        SleepCheck(250)
        val := ReadCookieValue()
    }
    if (val < 0 && IsRawDoughOnly()) {
        LogLine("SAFETY: Holding raw dough only (no shape/bake yet) — continuing straight to Cookie Cutter.")
        try Webhook.Event("BakeryOcrNote", "Bakery: Resumed raw dough", "Found uncut/unbaked dough in hand at Dough — continuing straight to Cookie Cutter instead of stopping.", 0x3498DB, false, 30)
        return 2
    }
    if IsCookieCardUnbaked() {
        LogLine("SAFETY: Holding cut-but-unbaked (???) cookie at Dough — skipping Cutter and routing straight to Oven.")
        try Webhook.Event("BakeryOcrNote", "Bakery: Resumed unbaked cookie", "Found cut-but-unbaked (???) cookie in hand at Dough — skipping Cutter and routing straight to Oven instead of Decor/Sell Shelf.", 0x3498DB, false, 30)
        return 3
    }
    Stats.lastValue := val
    WriteState()
    LogLine("SAFETY: Already holding a cookie at Dough — value: " (val >= 0 ? FormatValue(val) : "unreadable") " (VIP: " FormatValue(Cfg.minVipValue) ", Dev: " FormatValue(Cfg.minDevValue) ").")

    cookieSummary := CookieDescSummary(LastCookieInfo)
    cookieNoteLine := (cookieSummary != "") ? ("`nCookie: " cookieSummary) : ""
    if (Cfg.waitForDev && val >= 0 && val >= Cfg.minDevValue) {
        LogLine("SAFETY: Preserving Dev-tier leftover cookie (" FormatValue(val) ") — walking to Decor (checking Decorate) then Helpers/Counter...")
        try Webhook.Event("BakerySafety", "Bakery: Saved Dev-tier leftover cookie", "Found " FormatValue(val) " (" FormatExactInt(val) ") cookie already in hand at Dough — decorating if needed and routing to Dev wait." cookieNoteLine, 0x9B59B6, true, 15)
        WalkDoughToDecorAndEnsureDecorated()
        HandleHighValueCookie(val, true, false, cookieSummary)
        return 1
    }
    if (Cfg.waitForVip && val >= 0 && val >= Cfg.minVipValue) {
        LogLine("SAFETY: Preserving VIP-tier leftover cookie (" FormatValue(val) ") — walking to Decor (checking Decorate) then Helpers/Counter...")
        try Webhook.Event("BakerySafety", "Bakery: Saved VIP-tier leftover cookie", "Found " FormatValue(val) " (" FormatExactInt(val) ") cookie already in hand at Dough — decorating if needed and routing to VIP/Dev wait." cookieNoteLine, 0xFAA61A, true, 15)
        WalkDoughToDecorAndEnsureDecorated()
        HandleHighValueCookie(val, false, false, cookieSummary)
        return 1
    }
    if (val < 0) {
        CaptureFrame("leftover_unreadable")
        FlushFrames()
        if (!Cfg.sellUnreadable && (Cfg.waitForVip || Cfg.waitForDev)) {
            LogLine("SAFETY: Leftover cookie unreadable after reads — decorating if needed and holding for VIP/Dev.")
            try Webhook.Event("BakerySafety", "Bakery: Unreadable leftover safety hold", "Could not read leftover cookie at Dough. Decorating if needed and routing to VIP/Dev wait." cookieNoteLine, 0xFAA61A, true, 30)
            WalkDoughToDecorAndEnsureDecorated()
            HandleHighValueCookie(-1, false, false, cookieSummary)
            return 1
        }
        LogLine("WARNING: Leftover cookie unreadable (SellUnreadable=" Cfg.sellUnreadable ") — retrying in 3s instead of stopping.")
        SleepCheck(3000)
        return 1
    }

    LogLine("Leftover cookie (" FormatValue(val) ") is below hold threshold — clearing to Sell Shelf...")
    ClearLeftoverCookieFromDough()
    return 1
}

WalkDoughToDecorAndEnsureDecorated() {
    global ForceDecorLeftover
    decorZOffset := Max(0, Cfg.cutterForwardMs - Cfg.ovenBackMs + Cfg.ovenForwardMs - Cfg.decorBackMs + Cfg.decorForwardMs)
    HoldWalkMs(Cfg.backKey, 150)
    HoldWalkMs(Cfg.rightKey, Max(100, Cfg.cutterStepMs + Cfg.ovenStepMs + Cfg.decorStepMs))
    HoldWalkMs(Cfg.forwardKey, 150 + decorZOffset)
    SleepCheck(120)
    AlignStation("Decor", false)
    if (ForceDecorLeftover || IsDecoratePromptVisible()) {
        LogLine("Leftover recovery: decorating cookie at Decor before Helpers/Counter...")
        TapKey(Cfg.interactKey)
        dOk := WaitDecoratingDone()
        TapKey(Cfg.interactKey)
        SleepCheck(150)
        if dOk
            ForceDecorLeftover := false
    }
}

IsRawDoughOnly() {
    hwnd := BakeryHwnd()
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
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
    if RegExMatch(combined, "i)(?:p[e3]rf[e3]c|bak[e3]d|b[uv]rnt|raw|total\s*value)")
        return false
    return true
}

ClearLeftoverCookieFromDough() {
    global ConsecClearFails, ForceDecorLeftover
    decorZOffset := Max(0, Cfg.cutterForwardMs - Cfg.ovenBackMs + Cfg.ovenForwardMs - Cfg.decorBackMs + Cfg.decorForwardMs)
    HoldWalkMs(Cfg.backKey, 150)
    HoldWalkMs(Cfg.rightKey, Max(100, Cfg.cutterStepMs + Cfg.ovenStepMs + Cfg.decorStepMs))
    HoldWalkMs(Cfg.forwardKey, 150 + decorZOffset)
    SleepCheck(120)
    AlignStation("Decor", false)
    didDecor := false
    if (ConsecClearFails >= 1 || ForceDecorLeftover || IsDecoratePromptVisible()) {
        LogLine("Leftover clear: decorating cookie at Decor...")
        TapKey(Cfg.interactKey)
        didDecor := WaitDecoratingDone()
        TapKey(Cfg.interactKey)
        SleepCheck(220)
    }
    dx := 0
    if PlaceHeldCookieOnSellShelf(&dx, false) {
        ConsecClearFails := 0
        ForceDecorLeftover := false
        LogLine("Recovered: " (didDecor ? "decorated and " : "") "deposited leftover cookie on Sell Shelf.")
        return true
    }
    if !didDecor {
        HoldWalkMs(Cfg.leftKey, Cfg.shelfStepMs + dx)
        HoldWalkMs(Cfg.forwardKey, Max(0, Cfg.shelfBackMs - Cfg.shelfForwardMs))
        SleepCheck(120)
        AlignStation("Decor", true)
        TapKey(Cfg.interactKey)
        WaitDecoratingDone()
        TapKey(Cfg.interactKey)
        SleepCheck(220)
        dx2 := 0
        if PlaceHeldCookieOnSellShelf(&dx2, false) {
            ConsecClearFails := 0
            ForceDecorLeftover := false
            LogLine("Recovered: decorated and deposited leftover cookie.")
            return true
        }
    }
    ConsecClearFails += 1
    LogLine("WARNING: Could not clear leftover cookie automatically (#" ConsecClearFails ") — check Roblox.")
    return false
}

VerifyStationToast(stage, pattern, maxTries := 3, warnOnMiss := true) {
    hwnd := BakeryHwnd()
    if !hwnd
        return false
    lastTxt := ""
    Loop maxTries {
        try {
            WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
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
    hwnd := BakeryHwnd()
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
        txt := OcrRectPadded(Round(cx + cw * 0.685), Round(cy + ch * 0.115), Round(cw * 0.180), Round(ch * 0.060), 2.0, 16)
        return RegExMatch(txt, "i)(?:current|cook[il1]e)") > 0
    }
    return false
}

CheckCookieSold(&payout := "") {
    hwnd := BakeryHwnd()
    if !hwnd
        return false
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
        toast := OCR.FromRect(Round(cx + cw * 0.25), Round(cy + ch * 0.68), Round(cw * 0.50), Round(ch * 0.16), {scale: 2}).Text
        hasCoins := RegExMatch(toast, "i)(\+?\s*[\d.,]+\s*[KMBTQaQiSxSpOcNo]*)\s*gingerbread\s*coins", &pm) > 0
        hasWord := hasCoins || RegExMatch(toast, "i)gingerbread\s*coins") > 0
        if !IsCurrentCookieVisible() {
            if hasCoins
                payout := Trim(RegExReplace(pm[1], "\s+", "")) " Gingerbread Coins"
            return true
        }
        if hasWord {
            SleepCheck(250)
            if !IsCurrentCookieVisible() {
                if hasCoins
                    payout := Trim(RegExReplace(pm[1], "\s+", "")) " Gingerbread Coins"
                return true
            }
        }
        return false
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
    hwnd := BakeryHwnd()
    if !hwnd
        return ""
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
        scale := Min(3.0, Max(2.0, 2.0 * 1080 / ch))
        return OcrRectPadded(Round(cx + cw * 0.15), Round(cy + ch * 0.77), Round(cw * 0.70), Round(ch * 0.12), scale, 16)
    }
    return ""
}

ReadAxeToastWhite() {
    hwnd := BakeryHwnd()
    if !hwnd || !EnsureGdip()
        return ""
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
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
    hwnd := BakeryHwnd()
    if !hwnd
        return 0
    try {
        if (WinGetMinMax("ahk_id " hwnd) = -1)
            return 0
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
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

BakeryHwnd() => ScriptRunner.FindRobloxWindow(Cfg.window)

ForceWindowSize(targetW := 1024, targetH := 768) {
    hwnd := BakeryHwnd()
    if !hwnd
        return
    if (WinGetMinMax("ahk_id " hwnd) != 0) {
        WinRestore "ahk_id " hwnd
        Sleep 80
    }
    WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
    if (cw = targetW && ch = targetH)
        return
    WinGetPos &wx, &wy, &ww, &wh, "ahk_id " hwnd
    if (ww = cw && wh = ch && cw >= A_ScreenWidth - 4 && ch >= A_ScreenHeight - 4) {
        SendEvent "{F11}"
        Sleep 180
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
        WinGetPos &wx, &wy, &ww, &wh, "ahk_id " hwnd
    }
    bw := Max(0, ww - cw), bh := Max(0, wh - ch)
    newW := targetW + bw, newH := targetH + bh
    nx := Max(0, Min(wx, A_ScreenWidth - newW))
    ny := Max(0, Min(wy, A_ScreenHeight - newH))
    WinMove nx, ny, newW, newH, "ahk_id " hwnd
    Sleep 60
    if Cfg.trace {
        try {
            WinGetClientPos , , &cw2, &ch2, "ahk_id " hwnd
            if (cw2 != targetW || ch2 != targetH)
                LogLine(Format("TRACE ForceWindowSize got {}x{} (wanted {}x{})", cw2, ch2, targetW, targetH))
        }
    }
}

MarkSessionRestarted(reason) {
    global AxeEquipped, Zoomed
    if (!AxeEquipped && !Zoomed)
        return
    AxeEquipped := false
    Zoomed := false
    LogLine("Session restart detected (" reason ") — reset camera zoom and axe state for re-equip.")
    try Webhook.Event("BakeryRetry", "Bakery: Session restart detected", "Detected " reason " — will re-zoom camera and re-equip axe after reconnect.", 0xFAA61A, false, 60, false, "", "BakeryRetry:restart")
}

CheckRobloxRestart(hwnd) {
    global LastRobloxHwnd, LastRobloxPid
    if !hwnd
        return false
    pid := 0
    try pid := WinGetPID("ahk_id " hwnd)
    if (LastRobloxHwnd = 0) {
        LastRobloxHwnd := hwnd
        LastRobloxPid := pid
        return false
    }
    if (hwnd != LastRobloxHwnd || (pid && LastRobloxPid && pid != LastRobloxPid)) {
        oldH := LastRobloxHwnd, oldP := LastRobloxPid
        LastRobloxHwnd := hwnd
        LastRobloxPid := pid
        MarkSessionRestarted(Format("Roblox window/PID changed ({}:{} -> {}:{})", oldH, oldP, hwnd, pid))
        return true
    }
    return false
}

EnsureRobloxFocus(preferredHwnd := 0) {
    warned := false
    hwnd := (preferredHwnd && WinExist("ahk_id " preferredHwnd)) ? preferredHwnd : BakeryHwnd()
    while !hwnd {
        CheckFlags()
        MarkSessionRestarted("Roblox window closed/relaunching")
        if !warned {
            warned := true
            LogLine("WARNING: Roblox window not found — waiting for it to reopen (never-stop guard).")
            try Webhook.Event("Warn", "Bakery: Waiting for Roblox", "Roblox window not found (possibly rejoining) — waiting until it returns.", 0xFAA61A, false, 120)
        }
        SleepCheck(1000)
        hwnd := (preferredHwnd && WinExist("ahk_id " preferredHwnd)) ? preferredHwnd : BakeryHwnd()
    }
    if warned
        LogLine("Roblox window detected again — resuming.")
    CheckRobloxRestart(hwnd)
    if (WinGetMinMax("ahk_id " hwnd) != 0) {
        WinRestore "ahk_id " hwnd
        Sleep 80
    }
    if (WinActive("A") != hwnd) {
        WinActivate "ahk_id " hwnd
        WinWaitActive "ahk_id " hwnd, , 2
    }
    ForceWindowSize(Cfg.windowW, Cfg.windowH)
}

ClickClientFrac(fx, fy) {
    hwnd := BakeryHwnd()
    if !hwnd
        return
    WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
    x := Round(cx + cw * fx)
    y := Round(cy + ch * fy)
    MouseMove x, y, 0
    SleepCheck(10)
    MouseMove 2, 2, 0, "R"
    SleepCheck(10)
    MouseMove -2, -2, 0, "R"
    SleepCheck(15)
    Click "Down"
    SleepCheck(35)
    Click "Up"
}

TapKey(key) {
    CheckFlags()
    SendEvent "{" key " down}"
    Sleep 40
    SendEvent "{" key " up}"
}

HoldWalkMs(key, ms) {
    global Stats
    if (ms <= 0)
        return
    if IsSet(Stats) {
        if (key = Cfg.rightKey)
            Stats.loopDx += ms
        else if (key = Cfg.leftKey)
            Stats.loopDx -= ms
        else if (key = Cfg.forwardKey)
            Stats.loopDz += ms
        else if (key = Cfg.backKey)
            Stats.loopDz -= ms
    }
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
            WaitForSessionGuardDone()
            ScriptRunner.SetScriptBusy("bakery", true, 0)
        }
        Stats.phase := oldPhase
        WriteState()
    }
}

CheckFlags() {
    global InGuardWait
    CheckStopPauseFlags()
    if (!InGuardWait && ScriptRunner.IsGuardActive()) {
        InGuardWait := true
        try {
            ReleaseAllKeys()
            wasPassive := (Stats.phase = "waiting_vip" || Stats.phase = "waiting_dev")
            ScriptRunner.SetScriptBusy("bakery", false, 0)
            oldPhase := Stats.phase
            Stats.phase := "guard_wait"
            WriteState()
            LogLine("Paused for Session Guard (keep-alive / rejoin)...")
            WaitForSessionGuardDone()
            if !wasPassive {
                ScriptRunner.SetScriptBusy("bakery", true, 0)
                EnsureRobloxFocus()
            }
            Stats.phase := oldPhase
            WriteState()
            LogLine("Session Guard finished — resuming Bakery.")
        } finally {
            InGuardWait := false
        }
    }
}

YieldToSessionGuardIfNeeded() {
    global InGuardWait
    if InGuardWait
        return
    if ScriptRunner.IsGuardActive() {
        CheckFlags()
        return
    }
    if !ScriptRunner.IsGuardDeferred()
        return
    InGuardWait := true
    try {
        ReleaseAllKeys()
        ScriptRunner.SetScriptBusy("bakery", false, 0)
        oldPhase := Stats.phase
        Stats.phase := "guard_wait"
        WriteState()
        LogLine("Yielding to Session Guard for scheduled keep-alive sweep...")
        tStart := A_TickCount + 6000
        while (A_TickCount < tStart && !ScriptRunner.IsGuardActive() && ScriptRunner.IsGuardDeferred()) {
            if FileExist(StopFlag)
                throw BakeryStop("stop")
            Sleep 150
        }
        if ScriptRunner.IsGuardActive() {
            WaitForSessionGuardDone()
            LogLine("Session Guard sweep finished — resuming Bakery.")
        } else {
            LogLine("Session Guard did not start sweep (another macro may be busy) — resuming Bakery.")
        }
        Stats.phase := oldPhase
        WriteState()
    } finally {
        InGuardWait := false
    }
}

WaitForSessionGuardDone() {
    while ScriptRunner.IsGuardActive() {
        if FileExist(StopFlag)
            throw BakeryStop("stop")
        Sleep 200
    }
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
        ["resetEveryLoops",   "ResetEveryLoops",   6],
        ["doughForwardMs",    "DoughForwardMs",    890],
        ["doughLeftMs",       "DoughLeftMs",       740],
        ["afterDoughMs",      "AfterDoughMs",      350],
        ["cutterStepMs",      "CutterStepMs",      295],
        ["cutterForwardMs",   "CutterForwardMs",   145],
        ["cutterWaitMs",      "CutterWaitMs",      2200],
        ["ovenBackMs",        "OvenBackMs",        185],
        ["ovenStepMs",        "OvenStepMs",        425],
        ["ovenForwardMs",     "OvenForwardMs",     165],
        ["ovenTimeoutMs",     "OvenTimeoutMs",     12000],
        ["afterOvenMs",       "AfterOvenMs",       350],
        ["decorBackMs",       "DecorBackMs",       190],
        ["decorStepMs",       "DecorStepMs",       315],
        ["decorForwardMs",    "DecorForwardMs",    210],
        ["decorWaitMs",       "DecorWaitMs",       4500],
        ["shelfBackMs",       "ShelfBackMs",       185],
        ["shelfStepMs",       "ShelfStepMs",       255],
        ["shelfForwardMs",    "ShelfForwardMs",    0],
        ["afterShelfMs",      "AfterShelfMs",      350],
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
        ["devCounterForwardMs",   "DevCounterForwardMs",   400],
        ["devCounterRightMs",     "DevCounterRightMs",     700],
        ["devHelpersDownMs",      "DevHelpersDownMs",      425],
        ["alignEnabled",      "AlignEnabled",      1],
        ["alignDoughX",       "AlignDoughX",       0.312],
        ["alignDoughY",       "AlignDoughY",       0.382],
        ["alignCutterX",      "AlignCutterX",      0.387],
        ["alignCutterY",      "AlignCutterY",      0.460],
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
        hwnd := BakeryHwnd()
        if !hwnd
            return
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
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
    path := LogPath()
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
