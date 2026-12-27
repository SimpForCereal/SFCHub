#Requires AutoHotkey v2.0
#SingleInstance Force
; ============================================================================
;  SessionGuard.ahk - standalone multi-account Roblox session manager.
;  1) Sends a lightweight anti-AFK input (Space) to every enabled account every
;     10 minutes so Roblox's 20-min auto-rejoin never triggers.
;  2) Coordinates via ScriptRunner IPC so PresentDelivery (and future scripts)
;     are never interrupted while busy, and runs a proactive pre-hour sweep
;     when the next busy window is < 10 minutes away.
;  3) Monitors every enabled Roblox window for disconnect modals, honors
;     per-account Error 276 settings, and relaunches VIP servers safely.
; ============================================================================

CoordMode "Mouse", "Screen"
SendMode "Event"
DllCall("SetThreadDpiAwarenessContext", "ptr", -4, "ptr")

global APP_ROOT := FileExist(A_ScriptDir "\App.ahk") ? A_ScriptDir : ResolveParent(A_ScriptDir, 2)
global Cfg := {window: "ahk_exe RobloxPlayerBeta.exe"}
global St := {busy: false}

#Include %A_ScriptDir%\..\core\ScriptRunner.ahk
#Include %A_ScriptDir%\..\ocr\OCR.ahk
#Include %A_ScriptDir%\..\account\SecureAccount.ahk
#Include %A_ScriptDir%\..\webhook\Webhook.ahk

global IpcDir := ScriptRunner.IpcDir
global StatePath := ScriptRunner.GuardStatePath
global SignalPath := ScriptRunner.GuardSignalPath
global StopFlag := ScriptRunner.GuardStopFlag
global KeepAliveFlag := ScriptRunner.KeepAliveFlag
global KeepAliveIntervalSec := 600   ; 10 minutes
global PreWindowMinGapSec := 180     ; avoid repeating within 3 minutes

global Accounts := []
global LastIniMtime := ""
global LastCheck := Map()
global HandledHwnd := Map()
global AcctStatus := Map()
global LastInput := Map()
global Phase := "idle"               ; idle | keepalive | rejoining | deferred
global GuardActive := false
global SignalSeq := 0
global LastBeat := 0
global LastKeepAlive := 0
global NextKeepAlive := 0
global PreWindowDoneFor := 0

global LastOcrFull := Map()
global RobloxLogDir := EnvGet("LOCALAPPDATA") "\Roblox\logs"
global LogOffsets := Map()
global LastLogScan := 0

EnsureDir(IpcDir)
SignalSeq := ReadInitialSeq()
InitRobloxLogOffsets()
now0 := ScriptRunner.NowUtc()
NextKeepAlive := now0 + KeepAliveIntervalSec
OnExit(OnGuardExit)

LogLine("Session Guard started (PID " ProcessExist() ", keep-alive every 10m).")
RefreshAccounts(true)
WriteState()
SetTimer Tick, 500
return

; ------------------------------------------------------------ main loop --

Tick() {
    global GuardActive, Phase, LastBeat, NextKeepAlive
    if ShouldStop()
        ExitApp()
    if GuardActive
        return
    RefreshAccounts(false)
    EnsureAutoBind()

    nowMs := A_TickCount
    nowUtc := ScriptRunner.NowUtc()

    ; 1) Dual-layer disconnect monitoring:
    ;    a) Roblox client logs (%LOCALAPPDATA%\Roblox\logs) catch disconnects even when minimized/covered!
    logHit := ScanRobloxLogsForDisconnect()
    if logHit {
        matchedAcct := 0, matchedHwnd := 0, matchedDisc := logHit
        ; First: exact PID -> log-file UTC start-time match (works with multiple accounts & minimized windows)
        byLog := FindAccountForLogFile(logHit.name)
        if byLog {
            if (HandledHwnd.Has(byLog.acct.id) && HandledHwnd[byLog.acct.id] = byLog.hwnd) {
                matchedAcct := 0
            } else {
                matchedAcct := byLog.acct
                matchedHwnd := byLog.hwnd
            }
        }
        ; Second: OCR/PrintWindow modal match across enabled accounts
        if !matchedAcct && !byLog {
            enabledList := []
            for acct in Accounts {
                if !acct.enabled
                    continue
                hwnd := GetLiveHwnd(acct)
                if !hwnd
                    continue
                if (HandledHwnd.Has(acct.id) && HandledHwnd[acct.id] = hwnd)
                    continue
                enabledList.Push({acct: acct, hwnd: hwnd})
                d := DetectDisconnectForWindow(hwnd, true)
                if d {
                    matchedAcct := acct, matchedHwnd := hwnd, matchedDisc := d
                    break
                }
            }
            if (!matchedAcct && enabledList.Length = 1) {
                matchedAcct := enabledList[1].acct
                matchedHwnd := enabledList[1].hwnd
            }
            if (!matchedAcct && enabledList.Length > 1)
                LogLine("WARNING: Roblox log reported disconnect (" logHit.raw "), but could not match it to one of " enabledList.Length " running accounts.")
        }
        if matchedAcct {
            ; If the log line lacked a numeric error code, check the modal OCR so RejoinOn276=0 is always honored
            if (matchedDisc.source = "log" && matchedDisc.code = "") {
                modalDisc := DetectDisconnectForWindow(matchedHwnd, true)
                if modalDisc && modalDisc.code != ""
                    matchedDisc.code := modalDisc.code
            }
            LogLine("Roblox log reported disconnect: " logHit.raw " (code " (matchedDisc.code != "" ? matchedDisc.code : "unknown") ").")
            HandleAccountDisconnect(matchedAcct, matchedHwnd, matchedDisc)
            if ShouldStop()
                ExitApp()
            WriteState()
            return
        }
    }

    ;    b) Per-window visual OCR check (uses PrintWindow so covered windows are still inspected!)
    for acct in Accounts {
        if ShouldStop()
            ExitApp()
        if !acct.enabled {
            AcctStatus[acct.id] := "Disabled"
            continue
        }
        hwnd := GetLiveHwnd(acct)
        if !hwnd {
            if HandledHwnd.Has(acct.id)
                HandledHwnd.Delete(acct.id)
            AcctStatus[acct.id] := acct.boundHwnd ? "Closed" : "Unbound"
            continue
        }
        if (HandledHwnd.Has(acct.id) && HandledHwnd[acct.id] = hwnd)
            continue
        if (!AcctStatus.Has(acct.id) || AcctStatus[acct.id] = "Closed" || AcctStatus[acct.id] = "Unbound" || AcctStatus[acct.id] = "Disabled")
            AcctStatus[acct.id] := "Watching"
        if (!LastInput.Has(acct.id) || LastInput[acct.id] <= 0)
            LastInput[acct.id] := nowUtc

        prev := LastCheck.Has(acct.id) ? LastCheck[acct.id] : 0
        if (nowMs - prev < 4000)
            continue
        LastCheck[acct.id] := nowMs

        prevFull := LastOcrFull.Has(acct.id) ? LastOcrFull[acct.id] : 0
        forceOcr := (nowMs - prevFull >= 12000)
        if forceOcr
            LastOcrFull[acct.id] := nowMs

        disc := DetectDisconnectForWindow(hwnd, forceOcr)
        if disc {
            HandleAccountDisconnect(acct, hwnd, disc)
            if ShouldStop()
                ExitApp()
            WriteState()
            return
        }
    }

    ; 2) Keep-alive sweep (cooperative turn-taking: never overrules an active macro cycle,
    ;    except waiting_dev / waiting_vip passive holds and a 14m anti-AFK safety ceiling)
    forceFlag := FileExist(KeepAliveFlag) != ""
    reason := ShouldRunKeepAlive(nowUtc, forceFlag, &targetUtc)
    if (reason != "") {
        busyIds := ScriptRunner.ActiveBusyMacroIds("session_guard")
        if busyIds.Length {
            maxNonPdIdle := 0
            maxAnyIdle := 0
            pdOnlyBusy := (busyIds.Length = 1 && busyIds[1] = "present_delivery")
            for acct in Accounts {
                if (!acct.enabled || !GetLiveHwnd(acct))
                    continue
                li := LastInput.Has(acct.id) ? LastInput[acct.id] : nowUtc
                idle := Max(0, nowUtc - li)
                if (idle > maxAnyIdle)
                    maxAnyIdle := idle
                if (!IsPdAccount(acct) && idle > maxNonPdIdle)
                    maxNonPdIdle := idle
            }
            if (pdOnlyBusy && maxNonPdIdle >= 660) {
                LogLine("Keep-alive safety sweep (" maxNonPdIdle "s idle on non-PD account while PD busy) — jumping non-PD windows now.")
                RunKeepAliveSweep("afk-safety", 0, true, true)
                if ShouldStop()
                    ExitApp()
                WriteState()
                return
            }
            if (maxAnyIdle >= 840) {
                LogLine("Keep-alive hard deadline (" maxAnyIdle "s idle while [" JoinBusyIds(busyIds) "] busy) — forcing anti-AFK jump before 20m kick!")
                RunKeepAliveSweep("afk-deadline", 0, true, false)
                if ShouldStop()
                    ExitApp()
                WriteState()
                return
            }
            if (Phase != "deferred") {
                Phase := "deferred"
                WriteState()
                LogLine("Keep-alive (" reason ") waiting for active macro cycle [" JoinBusyIds(busyIds) "] to finish...")
            }
        } else {
            RunKeepAliveSweep(reason, targetUtc)
            if ShouldStop()
                ExitApp()
            WriteState()
            return
        }
    } else if (Phase = "deferred" && !ScriptRunner.AreMacrosBusy("session_guard")) {
        Phase := "idle"
        WriteState()
    }

    if (nowMs - LastBeat >= 1000) {
        WriteState()
        LastBeat := nowMs
    }
}

ShouldRunKeepAlive(nowUtc, forceFlag, &targetUtc) {
    global LastKeepAlive, NextKeepAlive, PreWindowDoneFor
    targetUtc := 0
    if forceFlag
        return "manual"
    elapsed := LastKeepAlive > 0 ? (nowUtc - LastKeepAlive) : KeepAliveIntervalSec
    if (nowUtc >= NextKeepAlive)
        return "interval"
    nextAct := ScriptRunner.SecondsUntilNextAction("session_guard")
    if (nextAct > 0 && nextAct < KeepAliveIntervalSec && elapsed >= PreWindowMinGapSec) {
        targetUtc := nowUtc + nextAct
        if (Abs(targetUtc - PreWindowDoneFor) > 60)
            return "pre-window"
    }
    return ""
}

JoinBusyIds(ids) {
    out := ""
    for idx, id in ids
        out .= (idx > 1 ? ", " : "") id
    return out
}

RunKeepAliveSweep(reason, targetUtc := 0, forceSafety := false, skipBusyPd := false) {
    global GuardActive, Phase, LastKeepAlive, NextKeepAlive, PreWindowDoneFor
    targets := []
    pdHwnd := 0
    for acct in Accounts {
        if !acct.enabled
            continue
        hwnd := GetLiveHwnd(acct)
        if !hwnd
            continue
        if (HandledHwnd.Has(acct.id) && HandledHwnd[acct.id] = hwnd)
            continue
        if (IsPdAccount(acct))
            pdHwnd := hwnd
        if (skipBusyPd && IsPdAccount(acct))
            continue
        targets.Push({acct: acct, hwnd: hwnd})
    }
    nowUtc := ScriptRunner.NowUtc()
    if !targets.Length {
        if (reason = "manual" && FileExist(KeepAliveFlag))
            try FileDelete KeepAliveFlag
        if !skipBusyPd {
            LastKeepAlive := nowUtc
            NextKeepAlive := nowUtc + KeepAliveIntervalSec
            if (targetUtc > 0)
                PreWindowDoneFor := targetUtc
            Phase := "idle"
        }
        return
    }

    ; Final race check right before claiming GuardActive so we never overrule a macro
    ; that started a new cycle in the same millisecond.
    if (!forceSafety && ScriptRunner.AreMacrosBusy("session_guard")) {
        Phase := "deferred"
        WriteState()
        return
    }
    if (reason = "manual" && FileExist(KeepAliveFlag))
        try FileDelete KeepAliveFlag
    GuardActive := true
    Phase := "keepalive"
    WriteState()
    prevHwnd := 0
    try prevHwnd := WinActive("A")
    zSnap := CaptureZOrderSnapshot()
    restoreHwnd := 0
    sentCount := 0
    aborted := false
    disconnected := []

    LogLine("Keep-alive sweep started (" reason ", " targets.Length " account" (targets.Length = 1 ? "" : "s") ").")
    try {
        for t in targets {
            if ShouldStop() {
                aborted := true
                break
            }
            if (!forceSafety && ScriptRunner.AreMacrosBusy("session_guard")) {
                LogLine("Keep-alive sweep paused — a macro became busy.")
                aborted := true
                break
            }
            if !WinExist("ahk_id " t.hwnd)
                continue
            try {
                preSpot := CaptureWindowPlacement(t.hwnd)
                wasMinimized := (WinGetMinMax("ahk_id " t.hwnd) = -1)
                if wasMinimized
                    WinRestore "ahk_id " t.hwnd
                WinActivate "ahk_id " t.hwnd
                if !WinWaitActive("ahk_id " t.hwnd, , 1.5) {
                    LogLine("WARNING: [" t.acct.name "] Could not focus window for keep-alive.")
                    continue
                }
                ; Let DWM finish bringing the window to the front, then run a guaranteed front-layer disconnect check
                Sleep (wasMinimized ? 350 : 150)
                LastCheck[t.acct.id] := A_TickCount
                LastOcrFull[t.acct.id] := A_TickCount
                if (disc := DetectDisconnectForWindow(t.hwnd, true)) {
                    disconnected.Push({acct: t.acct, hwnd: t.hwnd, disc: disc, spot: preSpot})
                    continue
                }
                SendEvent "{Space down}"
                Sleep 60
                SendEvent "{Space up}"
                Sleep 120
                LastInput[t.acct.id] := ScriptRunner.NowUtc()
                sentCount += 1
            } catch Error as e {
                LogLine("WARNING: [" t.acct.name "] Keep-alive failed: " e.Message)
            }
        }
        restoreHwnd := (pdHwnd && WinExist("ahk_id " pdHwnd)) ? pdHwnd : prevHwnd
        if (!disconnected.Length) {
            if (restoreHwnd && WinExist("ahk_id " restoreHwnd))
                try WinActivate "ahk_id " restoreHwnd
            try RestoreZOrder(zSnap)
        }
    } finally {
        finishUtc := ScriptRunner.NowUtc()
        if !aborted {
            LastKeepAlive := finishUtc
            NextKeepAlive := finishUtc + KeepAliveIntervalSec
            nextAct := ScriptRunner.SecondsUntilNextAction("session_guard")
            if (targetUtc > 0)
                PreWindowDoneFor := targetUtc
            else if (nextAct > 0 && nextAct < KeepAliveIntervalSec)
                PreWindowDoneFor := finishUtc + nextAct
            discSuffix := disconnected.Length ? (", " disconnected.Length " disconnected") : ""
            LogLine("Keep-alive sweep complete (" sentCount "/" targets.Length " sent" discSuffix "). Next in 10m.")
            try Webhook.Event("GuardSweep", "Session Guard: Keep-alive sweep", Format("Reason: {} | Sent: {}/{}{}`nNext sweep in 10m.", reason, sentCount, targets.Length, discSuffix), disconnected.Length ? 0xFAA61A : 0x5865F2, false, 300)
        }
        GuardActive := false
        Phase := aborted ? "deferred" : "idle"
    }

    ; Handle any disconnects discovered while windows were brought to the top
    replacedHwnds := Map()
    for item in disconnected {
        if ShouldStop()
            return
        if !WinExist("ahk_id " item.hwnd)
            continue
        HandleAccountDisconnect(item.acct, item.hwnd, item.disc, item.spot, false)
        if (item.acct.boundHwnd && item.acct.boundHwnd != item.hwnd)
            replacedHwnds[item.acct.id] := item.acct.boundHwnd
        WriteState()
    }
    if disconnected.Length {
        if (restoreHwnd && WinExist("ahk_id " restoreHwnd)) {
            stillLive := false
            for item in disconnected {
                if (item.hwnd = restoreHwnd) {
                    stillLive := true
                    break
                }
            }
            if !stillLive
                try WinActivate "ahk_id " restoreHwnd
        }
        try RestoreZOrder(zSnap, replacedHwnds)
    }
}

ShouldStop() {
    return FileExist(StopFlag) != ""
}

RefreshAccounts(force := false) {
    global Accounts, LastIniMtime
    mtime := FileExist(ReconnectAccounts.Ini) ? FileGetTime(ReconnectAccounts.Ini, "M") : ""
    if (!force && mtime = LastIniMtime)
        return
    LastIniMtime := mtime
    Accounts := ReconnectAccounts.List()
}

GetLiveHwnd(acct) {
    if !acct.boundHwnd
        return 0
    try {
        if !WinExist("ahk_id " acct.boundHwnd)
            return 0
        if !ScriptRunner.IsRobloxProcessHwnd(acct.boundHwnd)
            return 0
        return acct.boundHwnd
    }
    return 0
}

EnsureAutoBind() {
    global LastIniMtime
    enabledUnbound := []
    usedHwnds := Map()
    for acct in Accounts {
        if !acct.enabled
            continue
        hwnd := GetLiveHwnd(acct)
        if hwnd
            usedHwnds[hwnd] := true
        else
            enabledUnbound.Push(acct)
    }
    if (enabledUnbound.Length != 1)
        return
    freeHwnds := []
    try {
        for hwnd in ScriptRunner.ListRobloxHwnds() {
            if !usedHwnds.Has(hwnd)
                freeHwnds.Push(hwnd)
        }
    }
    if (freeHwnds.Length = 1) {
        acct := enabledUnbound[1]
        ReconnectAccounts.SetBoundHwnd(acct.id, freeHwnds[1])
        acct.boundHwnd := freeHwnds[1]
        if HandledHwnd.Has(acct.id)
            HandledHwnd.Delete(acct.id)
        AcctStatus[acct.id] := "Watching"
        LastIniMtime := FileExist(ReconnectAccounts.Ini) ? FileGetTime(ReconnectAccounts.Ini, "M") : ""
        LogLine("[" acct.name "] Auto-bound Roblox window (HWND " freeHwnds[1] ").")
        try Webhook.Event("GuardAutoBind", "Session Guard: Auto-bound window", "[" acct.name "] bound to HWND " freeHwnds[1] ".", 0x5865F2, false, 30)
    }
}

IsPdAccount(acct) {
    if acct.useForPD
        return true
    enabledCount := 0
    anyMarked := false
    for a in Accounts {
        if a.useForPD
            anyMarked := true
        if a.enabled
            enabledCount += 1
    }
    return !anyMarked && enabledCount = 1 && acct.enabled
}

; ---------------------------------------------------- disconnect handling --

HandleAccountDisconnect(acct, hwnd, disc, savedSpotOverride := 0, restoreZ := true) {
    global GuardActive, Phase, Cfg, LastIniMtime
    GuardActive := true
    Phase := "rejoining"
    try {
        codeLabel := disc.code != "" ? disc.code : "unknown"
        isPd := IsPdAccount(acct)
        Cfg.window := "ahk_id " hwnd
        snippet := StrReplace(StrReplace(SubStr(disc.raw, 1, 140), "`r", " "), "`n", " | ")
        LogLine("ERROR: [" acct.name "] Disconnected detected (Error Code: " codeLabel ") [" snippet "].")
        Webhook.Event("Disconnect", "[" acct.name "] Disconnected (error code " codeLabel ")", "Roblox lost its connection.", 0xFAA61A, true, 20)

        ; Per-account Error 276 policy
        if (disc.code = "276" && !acct.rejoinOn276) {
            HandledHwnd[acct.id] := hwnd
            AcctStatus[acct.id] := "Error276"
            LogLine("[" acct.name "] Error 276 detected (Rejoin on 276 is OFF) - leaving Roblox open.")
            Webhook.Event("RejoinFail", "[" acct.name "] Stopped: error 276", "Rejoin on 276 is OFF for this account. Roblox was left open.", 0xED4245, true, 0, true)
            if isPd
                EmitSignal("stopped", codeLabel, acct.name, hwnd, "Error 276 (Rejoin on 276 is OFF)")
            return
        }

        vip := ReconnectAccounts.LoadVip(acct.id)
        if (vip = "" || VipUrl.Parse(vip) = "") {
            HandledHwnd[acct.id] := hwnd
            AcctStatus[acct.id] := "NoVIP"
            LogLine("[" acct.name "] " (vip = "" ? "No VIP link saved" : "Invalid VIP link") " - leaving Roblox open.")
            Webhook.Event("RejoinFail", "[" acct.name "] No usable VIP link", "Error code " codeLabel ". Set a valid VIP link in Session Guard.", 0xED4245, true, 0, true)
            if isPd
                EmitSignal("paused", codeLabel, acct.name, hwnd, "No usable VIP link for " acct.name)
            return
        }

        AcctStatus[acct.id] := "Rejoining"
        WriteState()
        if isPd
            EmitSignal("rejoining", codeLabel, acct.name, hwnd, "Rejoining VIP server for " acct.name)

        existingPids := SnapshotRobloxPids()
        savedSpot := savedSpotOverride ? savedSpotOverride : CaptureWindowPlacement(hwnd)
        zSnap := restoreZ ? CaptureZOrderSnapshot() : 0
        oldLogPaths := FindLogPathsForHwnd(hwnd)
        LogLine("[" acct.name "] Closing disconnected Roblox window...")
        CloseRobloxWindow(hwnd)
        ; Advance the closed process's log file(s) whether OCR or log triggered the rejoin so final flushed lines don't re-trigger
        if (disc.HasOwnProp("path") && disc.path != "")
            oldLogPaths.Push(disc.path)
        for p in oldLogPaths {
            if FileExist(p) {
                try LogOffsets[p] := FileGetSize(p)
            }
        }
        if !SleepOrStop(2000)
            return

        LogLine("[" acct.name "] Launching VIP server...")
        res := ReconnectAccounts.Launch(acct.id)
        if !res.ok {
            HandledHwnd[acct.id] := hwnd
            AcctStatus[acct.id] := "Failed"
            LogLine("ERROR: [" acct.name "] " res.msg)
            Webhook.Event("RejoinFail", "[" acct.name "] Could not launch VIP link", res.msg, 0xED4245, true, 0, true)
            if isPd
                EmitSignal("paused", codeLabel, acct.name, 0, res.msg)
            return
        }

        newHwnd := WaitForNewRobloxWindow(existingPids, 60000)
        if !newHwnd {
            AcctStatus[acct.id] := "Failed"
            LogLine("ERROR: [" acct.name "] VIP rejoin timed out (no new Roblox window).")
            Webhook.Event("RejoinFail", "[" acct.name "] Rejoin timed out", "No new Roblox window opened within 60 seconds.", 0xED4245, true, 0, true)
            if isPd
                EmitSignal("paused", codeLabel, acct.name, 0, "VIP rejoin timed out")
            return
        }

        ReconnectAccounts.SetBoundHwnd(acct.id, newHwnd)
        acct.boundHwnd := newHwnd
        LastIniMtime := FileExist(ReconnectAccounts.Ini) ? FileGetTime(ReconnectAccounts.Ini, "M") : ""
        Cfg.window := "ahk_id " newHwnd

        if !SleepOrStop(6000)
            return
        if savedSpot {
            try {
                RestoreWindowPlacement(newHwnd, savedSpot)
                LogLine("[" acct.name "] Restored window placement (" FormatWindowSpot(savedSpot) ").")
            }
        } else if isPd {
            try ForceWindowClientSize(newHwnd, 1024, 768)
        }

        ; Poll dynamically up to ~30s so slower multi-account launches settle before checking state
        cleanChecks := 0
        deadline := A_TickCount + 30000
        while (A_TickCount < deadline) {
            if ShouldStop()
                return
            if !WinExist("ahk_id " newHwnd) {
                AcctStatus[acct.id] := "Failed"
                LogLine("ERROR: [" acct.name "] Newly launched Roblox window closed unexpectedly.")
                Webhook.Event("RejoinFail", "[" acct.name "] Roblox closed after launch", "Window closed while loading back into VIP server.", 0xED4245, true, 0, true)
                if isPd
                    EmitSignal("paused", codeLabel, acct.name, 0, "Roblox closed while loading")
                return
            }
            if SignInScreenVisible(newHwnd) {
                HandledHwnd[acct.id] := newHwnd
                AcctStatus[acct.id] := "SignIn"
                LogLine("ERROR: [" acct.name "] Opened on sign-in screen - set the account in Session Guard.")
                Webhook.Event("RejoinFail", "[" acct.name "] Sign-in required", "Roblox opened on the sign-in screen. Link the account in Session Guard.", 0xED4245, true, 0, true)
                if isPd
                    EmitSignal("paused", codeLabel, acct.name, newHwnd, "Roblox opened on the sign-in screen")
                return
            }
            if (again := DetectDisconnectForWindow(newHwnd, true)) {
                aCode := again.code != "" ? again.code : "unknown"
                HandledHwnd[acct.id] := newHwnd
                AcctStatus[acct.id] := "Failed"
                LogLine("ERROR: [" acct.name "] Still disconnected after rejoin (Error Code: " aCode ").")
                Webhook.Event("RejoinFail", "[" acct.name "] Still disconnected", "Error code " aCode " after rejoining.", 0xED4245, true, 0, true)
                if isPd
                    EmitSignal("paused", aCode, acct.name, newHwnd, "Still disconnected after rejoin")
                return
            }
            cleanChecks += 1
            if (cleanChecks >= 4)  ; ~10s clean after initial 6s launch
                break
            if !SleepOrStop(2500)
                return
        }

        ; Re-apply saved spot once more in case Roblox reset its window bounds while loading
        if savedSpot {
            try RestoreWindowPlacement(newHwnd, savedSpot, true)
        }
        if zSnap {
            try RestoreZOrder(zSnap, Map(acct.id, newHwnd))
        }

        ; Advance startup log offset(s) for the newly launched window so benign launch chatter never re-triggers
        for p in FindLogPathsForHwnd(newHwnd) {
            if FileExist(p) {
                try LogOffsets[p] := FileGetSize(p)
            }
        }

        if HandledHwnd.Has(acct.id)
            HandledHwnd.Delete(acct.id)
        AcctStatus[acct.id] := "Watching"
        LastCheck[acct.id] := A_TickCount
        LastInput[acct.id] := ScriptRunner.NowUtc()
        LogLine("[" acct.name "] Rejoined VIP server successfully (HWND " newHwnd ").")
        Webhook.Event("Rejoin", "[" acct.name "] Rejoined VIP server", "Recovered from error code " codeLabel ".", 0x3BA55D, true, 20)
        if isPd
            EmitSignal("reconnected", codeLabel, acct.name, newHwnd, "Rejoined VIP server")
    } finally {
        GuardActive := false
        Phase := "idle"
    }
}

; ---------------------------------------------------- window & OCR helpers --

SnapshotRobloxPids() {
    pids := Map()
    try {
        for hwnd in ScriptRunner.ListRobloxHwnds()
            pids[WinGetPID("ahk_id " hwnd)] := true
    }
    return pids
}

WaitForNewRobloxWindow(existingPids, timeoutMs := 60000) {
    tEnd := A_TickCount + timeoutMs
    while (A_TickCount < tEnd) {
        if ShouldStop()
            return 0
        try {
            for hwnd in ScriptRunner.ListRobloxHwnds() {
                pid := WinGetPID("ahk_id " hwnd)
                if existingPids.Has(pid)
                    continue
                if !DllCall("user32\IsWindowVisible", "ptr", hwnd, "int")
                    continue
                WinGetClientPos , , &cw, &ch, "ahk_id " hwnd
                if (cw < 200 || ch < 150)
                    continue
                return hwnd
            }
        }
        Sleep 250
    }
    return 0
}

CloseRobloxWindow(hwnd) {
    if !WinExist("ahk_id " hwnd)
        return true
    pid := 0
    try pid := WinGetPID("ahk_id " hwnd)
    Loop 2 {
        try {
            WinActivate "ahk_id " hwnd
            if WinWaitActive("ahk_id " hwnd, , 1.5)
                SendEvent "!{F4}"
        }
        tClose := A_TickCount + 3000
        while (A_TickCount < tClose) {
            if ShouldStop()
                return false
            if !WinExist("ahk_id " hwnd)
                return true
            Sleep 100
        }
    }
    if WinExist("ahk_id " hwnd) {
        try PostMessage 0x0010, 0, 0, , "ahk_id " hwnd
        Sleep 1000
    }
    if WinExist("ahk_id " hwnd) {
        try WinClose "ahk_id " hwnd
        Sleep 1000
    }
    ; Force-kill a frozen/hung Roblox PID so it never lingers or fights the relaunch.
    if (pid && ProcessExist(pid)) {
        try ProcessClose pid
        tKill := A_TickCount + 3000
        while (A_TickCount < tKill && ProcessExist(pid))
            Sleep 100
    }
    return !WinExist("ahk_id " hwnd)
}

CaptureWindowPlacement(hwnd) {
    if !hwnd || !WinExist("ahk_id " hwnd)
        return 0
    try {
        minMax := WinGetMinMax("ahk_id " hwnd)
        wp := Buffer(44, 0)
        NumPut("uint", 44, wp, 0)
        hasWp := DllCall("user32\GetWindowPlacement", "ptr", hwnd, "ptr", wp, "int") != 0
        wx := 0, wy := 0, ww := 0, wh := 0
        if (minMax = 0)
            WinGetPos &wx, &wy, &ww, &wh, "ahk_id " hwnd
        else if !hasWp
            return 0
        return {state: minMax, x: wx, y: wy, w: ww, h: wh, wp: hasWp ? wp : 0}
    } catch {
        return 0
    }
}

FormatWindowSpot(spot) {
    if (spot.state = 1 && spot.wp) {
        nl := NumGet(spot.wp, 28, "int"), nt := NumGet(spot.wp, 32, "int")
        return "maximized @ " nl "," nt
    }
    if (spot.state = -1 && spot.wp) {
        nl := NumGet(spot.wp, 28, "int"), nt := NumGet(spot.wp, 32, "int")
        nw := NumGet(spot.wp, 36, "int") - nl, nh := NumGet(spot.wp, 40, "int") - nt
        return "minimized -> " nl "," nt " " nw "x" nh
    }
    return spot.x "," spot.y " " spot.w "x" spot.h
}

RestoreWindowPlacement(hwnd, spot, onlyIfMoved := false) {
    if !spot || !hwnd || !WinExist("ahk_id " hwnd)
        return
    if (spot.state = 0) {
        if onlyIfMoved {
            if (WinGetMinMax("ahk_id " hwnd) = 0) {
                WinGetPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
                if (Abs(cx - spot.x) <= 2 && Abs(cy - spot.y) <= 2 && Abs(cw - spot.w) <= 2 && Abs(ch - spot.h) <= 2)
                    return
            }
        }
        if (WinGetMinMax("ahk_id " hwnd) != 0)
            WinRestore "ahk_id " hwnd
        WinMove spot.x, spot.y, spot.w, spot.h, "ahk_id " hwnd
        return
    }
    if !spot.wp
        return
    ; Maximized (1) or minimized (-1): restore via WINDOWPLACEMENT so multi-monitor bounds match
    targetShow := (spot.state = 1) ? 3 : ((NumGet(spot.wp, 4, "uint") & 2) ? 3 : 1)
    if onlyIfMoved {
        curState := WinGetMinMax("ahk_id " hwnd)
        if (targetShow = 3 && curState = 1) {
            curWp := Buffer(44, 0), NumPut("uint", 44, curWp, 0)
            if DllCall("user32\GetWindowPlacement", "ptr", hwnd, "ptr", curWp, "int") {
                if (NumGet(curWp, 28, "int") = NumGet(spot.wp, 28, "int") && NumGet(curWp, 32, "int") = NumGet(spot.wp, 32, "int"))
                    return
            }
        }
    }
    wpCopy := Buffer(44, 0)
    DllCall("ntdll\RtlMoveMemory", "ptr", wpCopy, "ptr", spot.wp, "uptr", 44)
    NumPut("uint", targetShow, wpCopy, 8)  ; showCmd: SW_SHOWMAXIMIZED (3) or SW_SHOWNORMAL (1)
    DllCall("user32\SetWindowPlacement", "ptr", hwnd, "ptr", wpCopy, "int")
}

CaptureZOrderSnapshot() {
    acctByHwnd := Map()
    for acct in Accounts {
        hwnd := GetLiveHwnd(acct)
        if hwnd
            acctByHwnd[hwnd] := acct.id
    }
    snap := []
    ; WinGetList returns matching Roblox windows in top-to-bottom Z-order without reading any other programs.
    try {
        for hwnd in ScriptRunner.ListRobloxHwnds() {
            if acctByHwnd.Has(hwnd) {
                snap.Push({hwnd: hwnd, acctId: acctByHwnd[hwnd]})
                continue
            }
            if !DllCall("user32\IsWindowVisible", "ptr", hwnd, "int")
                continue
            WinGetClientPos , , &cw, &ch, "ahk_id " hwnd
            if (cw >= 200 && ch >= 150)
                snap.Push({hwnd: hwnd, acctId: ""})
        }
    }
    return snap
}

RestoreZOrder(snap, replacedHwnds := 0) {
    if !IsObject(snap) || snap.Length < 2
        return
    ; Walk top-to-bottom among Roblox windows only: anchor each subsequent Roblox window directly
    ; beneath the previous Roblox window using SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE (0x0013).
    prevRbx := 0
    for entry in snap {
        h := (entry.acctId != "" && IsObject(replacedHwnds) && replacedHwnds.Has(entry.acctId))
            ? replacedHwnds[entry.acctId]
            : entry.hwnd
        if !h || !WinExist("ahk_id " h)
            continue
        if !prevRbx {
            prevRbx := h
            continue
        }
        try {
            DllCall("user32\SetWindowPos", "ptr", h, "ptr", prevRbx, "int", 0, "int", 0, "int", 0, "int", 0, "uint", 0x0013)
            prevRbx := h
        }
    }
}

ForceWindowClientSize(hwnd, targetW, targetH) {
    if !WinExist("ahk_id " hwnd)
        return
    WinGetPos &wx, &wy, &ww, &wh, "ahk_id " hwnd
    WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
    if (cw = targetW && ch = targetH)
        return
    WinMove wx, wy, ww + (targetW - cw), wh + (targetH - ch), "ahk_id " hwnd
}

SleepOrStop(ms) {
    tEnd := A_TickCount + ms
    while (A_TickCount < tEnd) {
        if ShouldStop()
            return false
        Sleep 100
    }
    return true
}

IsWindowTopAtCenter(hwnd) {
    try {
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
        if (cw < 1 || ch < 1)
            return false
        pt := Buffer(8, 0)
        NumPut("int", cx + cw // 2, "int", cy + ch // 2, pt)
        hitHwnd := DllCall("user32\WindowFromPoint", "int64", NumGet(pt, 0, "int64"), "ptr")
        rootHwnd := hitHwnd ? DllCall("user32\GetAncestor", "ptr", hitHwnd, "uint", 2, "ptr") : 0
        return (rootHwnd = hwnd)
    }
    return false
}

SignInScreenVisible(hwnd) {
    if !hwnd || !WinExist("ahk_id " hwnd)
        return false
    text := ""
    hbmPrint := 0
    try {
        if (WinGetMinMax("ahk_id " hwnd) = -1)
            return false
        WinGetClientPos &x, &y, &w, &h, "ahk_id " hwnd
        if (w < 100 || h < 100)
            return false
        hbmPrint := CaptureWindowRectBmp(hwnd, x, y, w, h)
        if hbmPrint {
            text := OCR.FromBitmap(hbmPrint, {scale: 2}).Text
        } else if IsWindowTopAtCenter(hwnd) {
            text := OCR.FromRect(x, y, w, h, {scale: 2}).Text
        } else {
            return false
        }
    } catch {
        return false
    } finally {
        if hbmPrint
            DllCall("gdi32\DeleteObject", "ptr", hbmPrint)
    }
    return RegExMatch(text, "i)create\s*account") && RegExMatch(text, "i)sign\s*in|log\s*in")
}

GetProcessStartEpochUtc(pid) {
    hProc := DllCall("kernel32\OpenProcess", "uint", 0x1000, "int", 0, "uint", pid, "ptr")
    if !hProc
        return 0
    try {
        ct := Buffer(8, 0), et := Buffer(8, 0), kt := Buffer(8, 0), ut := Buffer(8, 0)
        if !DllCall("kernel32\GetProcessTimes", "ptr", hProc, "ptr", ct, "ptr", et, "ptr", kt, "ptr", ut, "int")
            return 0
        st := Buffer(16, 0)
        if !DllCall("kernel32\FileTimeToSystemTime", "ptr", ct, "ptr", st, "int")
            return 0
        ts := Format("{:04d}{:02d}{:02d}{:02d}{:02d}{:02d}"
            , NumGet(st, 0, "ushort"), NumGet(st, 2, "ushort"), NumGet(st, 6, "ushort")
            , NumGet(st, 8, "ushort"), NumGet(st, 10, "ushort"), NumGet(st, 12, "ushort"))
        return DateDiff(ts, "19700101000000", "Seconds")
    } finally {
        DllCall("kernel32\CloseHandle", "ptr", hProc)
    }
}

FindAccountForLogFile(logName) {
    if !RegExMatch(logName, "_(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z_Player_", &m)
        return 0
    logEpoch := DateDiff(m[1] m[2] m[3] m[4] m[5] m[6], "19700101000000", "Seconds")
    bestAcct := 0, bestHwnd := 0, bestDiff := 999999, tie := false
    for acct in Accounts {
        if !acct.enabled
            continue
        hwnd := GetLiveHwnd(acct)
        if !hwnd
            continue
        pid := 0
        try pid := WinGetPID("ahk_id " hwnd)
        if !pid
            continue
        pEpoch := GetProcessStartEpochUtc(pid)
        if !pEpoch
            continue
        diff := logEpoch - pEpoch
        ; Roblox creates the player log within a few seconds after process creation
        if (diff >= -2 && diff <= 20) {
            absDiff := Abs(diff)
            if (absDiff < bestDiff) {
                bestDiff := absDiff
                bestAcct := acct
                bestHwnd := hwnd
                tie := false
            } else if (absDiff = bestDiff) {
                tie := true
            }
        }
    }
    if (bestAcct && !tie)
        return {acct: bestAcct, hwnd: bestHwnd}
    return 0
}

InitRobloxLogOffsets() {
    global LogOffsets
    if !DirExist(RobloxLogDir)
        return
    Loop Files, RobloxLogDir "\*_Player_*_last.log" {
        if InStr(A_LoopFileName, "CrashHandler")
            continue
        LogOffsets[A_LoopFileFullPath] := A_LoopFileSize
    }
}

FindLogPathsForHwnd(hwnd) {
    paths := []
    pid := 0
    try pid := WinGetPID("ahk_id " hwnd)
    if !pid
        return paths
    pEpoch := GetProcessStartEpochUtc(pid)
    if !pEpoch || !DirExist(RobloxLogDir)
        return paths
    Loop Files, RobloxLogDir "\*_Player_*_last.log" {
        if InStr(A_LoopFileName, "CrashHandler")
            continue
        if RegExMatch(A_LoopFileName, "_(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z_Player_", &m) {
            diff := DateDiff(m[1] m[2] m[3] m[4] m[5] m[6], "19700101000000", "Seconds") - pEpoch
            if (diff >= -2 && diff <= 20)
                paths.Push(A_LoopFileFullPath)
        }
    }
    return paths
}

GetLiveRobloxStartEpochs() {
    epochs := []
    try {
        for hwnd in ScriptRunner.ListRobloxHwnds() {
            pid := 0
            try pid := WinGetPID("ahk_id " hwnd)
            if !pid
                continue
            ep := GetProcessStartEpochUtc(pid)
            if ep
                epochs.Push(ep)
        }
    }
    return epochs
}

LogMatchesAnyEpoch(logName, epochs) {
    if !epochs.Length || !RegExMatch(logName, "_(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z_Player_", &m)
        return false
    logEpoch := DateDiff(m[1] m[2] m[3] m[4] m[5] m[6], "19700101000000", "Seconds")
    for ep in epochs {
        diff := logEpoch - ep
        if (diff >= -2 && diff <= 20)
            return true
    }
    return false
}

ScanRobloxLogsForDisconnect() {
    global LogOffsets, LastLogScan
    if (A_TickCount - LastLogScan < 4000)
        return 0
    LastLogScan := A_TickCount
    if !DirExist(RobloxLogDir)
        return 0
    liveEpochs := GetLiveRobloxStartEpochs()
    Loop Files, RobloxLogDir "\*_Player_*_last.log" {
        if InStr(A_LoopFileName, "CrashHandler")
            continue
        path := A_LoopFileFullPath
        name := A_LoopFileName
        curSize := A_LoopFileSize
        prevOff := LogOffsets.Has(path) ? LogOffsets[path] : 0
        if (curSize <= prevOff) {
            if (curSize < prevOff)
                LogOffsets[path] := 0
            continue
        }
        LogOffsets[path] := curSize
        ; Skip logs belonging to already-closed Roblox processes (prevents post-rejoin stale warnings)
        if !LogMatchesAnyEpoch(name, liveEpochs)
            continue
        chunk := ""
        try {
            f := FileOpen(path, "r")
            if !IsObject(f)
                continue
            readStart := Max(prevOff, curSize - 65536)
            f.Seek(readStart, 0)
            chunk := f.Read()
            f.Close()
        } catch {
            continue
        }
        if (chunk = "")
            continue
        Loop Parse, chunk, "`n", "`r" {
            line := A_LoopField
            if RegExMatch(line, "i)HttpTraceError|CURLOPT_ERRORBUFFER|SignalRCoreError|error\s*code[:\s]+0x[0-9a-f]+")
                continue
            if RegExMatch(line, "i)(?:Client has been disconnected with reason:|Disconnected with reason:|Lost connection with reason\s*:|Sending disconnect with reason:|Failed to connect to the Game|Join error|Server shutdown|You have been kicked|Error Code[:\s]+(?!0x)[1-9]\d{1,3}(?![0-9a-fA-FxX]))(.*)$", &m) {
                reason := Trim(m[0])
                ; Skip routine user-initiated leave / teleport transitions
                if RegExMatch(reason, "i)Sending disconnect with reason:\s*(?:1\b|0\b|-1\b)")
                    continue
                code := ParseDisconnectCode(reason)
                return {disconnected: true, code: code, raw: reason, source: "log", name: name, path: path}
            }
        }
    }
    return 0
}

ParseDisconnectCode(txt) {
    if RegExMatch(txt, "i)(?:error\s*code|code)[:\s#\(\-]*([0-9IlOoZzSsBbGgTtQq|]{2,4})\b", &m) {
        c := StrUpper(m[1])
        c := StrReplace(c, "|", "1")
        c := StrReplace(c, "I", "1")
        c := StrReplace(c, "L", "1")
        c := StrReplace(c, "O", "0")
        c := StrReplace(c, "Z", "2")
        c := StrReplace(c, "S", "5")
        c := StrReplace(c, "B", "8")
        c := StrReplace(c, "G", "6")
        c := StrReplace(c, "T", "7")
        c := StrReplace(c, "Q", "9")
        if RegExMatch(c, "^\d{2,4}$")
            return c
    }
    ; Infer known Roblox codes from message text when OCR misses the digits
    if RegExMatch(txt, "i)another\s*device|different\s*device|other\s*device|same\s*account\s*launched")
        return "273"
    if RegExMatch(txt, "i)idle\s*for\s*20")
        return "278"
    if RegExMatch(txt, "i)unexpected\s*client\s*behavior")
        return "268"
    if RegExMatch(txt, "i)kicked\s*from\s*this\s*(?:experience|game)|you\s*have\s*been\s*kicked")
        return "267"
    if RegExMatch(txt, "i)id\s*not\s*found|join\s*error|private\s*server.*(?:expired|invalid|not\s*found|no\s*longer)|\b276\b")
        return "276"
    if RegExMatch(txt, "i)maintenance|roblox\s*is\s*having")
        return "529"
    return ""
}

CaptureWindowRectBmp(hwnd, rx0, ry0, rw, rh) {
    ; PrintWindow(PW_RENDERFULLCONTENT=2) renders the full window (incl. border/titlebar),
    ; so capture (ww, wh) and blit from (rx0 - wx, ry0 - wy) for exact client-rect alignment.
    if (rw <= 0 || rh <= 0)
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

DetectDisconnectForWindow(hwnd, forceOcr := false) {
    if !hwnd || !WinExist("ahk_id " hwnd)
        return 0
    try {
        if (WinGetMinMax("ahk_id " hwnd) = -1)
            return 0
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
    } catch {
        return 0
    }
    if (cw < 200 || ch < 150)
        return 0
    if !EnsureGdip()
        return 0

    ; Generous centered modal zone — handles 800x600 up through 2560x1440 / fullscreen
    rx0 := Round(cx + cw * 0.15), ry0 := Round(cy + ch * 0.22)
    rw := Round(cw * 0.70), rh := Round(ch * 0.56)

    ; Try direct PrintWindow capture first (works even when covered by browser/Discord/other Roblox!)
    pBmp := 0
    ownedHbm := 0
    usedPrint := false
    hbmPrint := CaptureWindowRectBmp(hwnd, rx0, ry0, rw, rh)
    if hbmPrint {
        ownedHbm := hbmPrint
        if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbmPrint, "ptr", 0, "ptr*", &pBmp) = 0 && pBmp)
            usedPrint := true
    }

    isTopAtCenter := IsWindowTopAtCenter(hwnd)

    if !usedPrint {
        if ownedHbm {
            DllCall("gdi32\DeleteObject", "ptr", ownedHbm)
            ownedHbm := 0
        }
        if !isTopAtCenter
            return 0
        hbmScr := OCR.CreateHBitmap(rx0, ry0, rw, rh, 0, 1)
        if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbmScr.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
            return 0
    }

    ; Check dark-neutral modal fill across a tolerant 5x5 interior grid (covers RGB 20..92 for old & new Roblox UI)
    hits := 0
    nonBlack := 0
    try {
        Loop 5 {
            gx := 0.25 + (A_Index - 1) * 0.125
            Loop 5 {
                gy := 0.25 + (A_Index - 1) * 0.125
                px := Min(rw - 1, Max(0, Round(rw * gx)))
                py := Min(rh - 1, Max(0, Round(rh * gy)))
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", px, "int", py, "uint*", &argb) = 0) {
                    r := (argb >> 16) & 0xFF, g := (argb >> 8) & 0xFF, b := argb & 0xFF
                    if (r + g + b > 15)
                        nonBlack += 1
                    if (r >= 20 && r <= 92 && g >= 20 && g <= 92 && b >= 22 && b <= 96 && Abs(r - g) <= 14 && Abs(g - b) <= 14)
                        hits += 1
                }
            }
        }
    } finally {
        if pBmp {
            DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
            pBmp := 0
        }
    }

    ; If PrintWindow returned an all-black D3D buffer, fall back to screen capture when unobstructed
    if (usedPrint && nonBlack < 3) {
        if ownedHbm
            DllCall("gdi32\DeleteObject", "ptr", ownedHbm), ownedHbm := 0
        usedPrint := false
        if !isTopAtCenter
            return 0
    }

    ; Skip OCR only when it's neither dark-modal-like nor a periodic forceOcr sweep
    if (hits < 7 && !forceOcr) {
        if ownedHbm
            DllCall("gdi32\DeleteObject", "ptr", ownedHbm)
        return 0
    }

    txt := ""
    try {
        if (usedPrint && ownedHbm) {
            res := OCR.FromBitmap(ownedHbm, {scale: 2})
            txt := res.Text
        } else if isTopAtCenter {
            res := OCR.FromRect(rx0, ry0, rw, rh, {scale: 2})
            txt := res.Text
        }
    } catch {
        txt := ""
    } finally {
        if ownedHbm
            DllCall("gdi32\DeleteObject", "ptr", ownedHbm)
    }

    if (txt = "")
        return 0
    if !RegExMatch(txt, "i)disconnected|error\s*code|same\s*account|another\s*device|other\s*device|different\s*device|lost\s*connection|connection\s*lost|connection\s*timed\s*out|kicked\s*from|server\s*shut|game\s*shutdown|idle\s*for\s*20|reconnect\s*if|failed\s*to\s*connect|unable\s*to\s*connect|unable\s*to\s*join|check\s*your\s*internet|join\s*error|error\s*id\s*=|please\s*try\s*again\s*later|maintenance|restricted|no\s*longer\s*valid|teleport\s*failed")
        return 0
    code := ParseDisconnectCode(txt)
    return {disconnected: true, code: code, raw: txt, source: "ocr"}
}

; ------------------------------------------------------- IPC & utilities --

ReadInitialSeq() {
    try return Integer(IniRead(SignalPath, "signal", "Seq", "0"))
    return 0
}

EmitSignal(sigType, code, acctName, hwnd, msg) {
    global SignalSeq
    SignalSeq += 1
    EnsureDir(IpcDir)
    try {
        IniWrite SignalSeq, SignalPath, "signal", "Seq"
        IniWrite sigType, SignalPath, "signal", "Type"
        IniWrite code, SignalPath, "signal", "Code"
        IniWrite acctName, SignalPath, "signal", "Account"
        IniWrite hwnd, SignalPath, "signal", "Hwnd"
        IniWrite msg, SignalPath, "signal", "Msg"
    }
}

WriteState() {
    EnsureDir(IpcDir)
    try {
        IniWrite 1, StatePath, "status", "Running"
        IniWrite ProcessExist(), StatePath, "status", "Pid"
        IniWrite A_TickCount, StatePath, "status", "Heartbeat"
        IniWrite (GuardActive ? 1 : 0), StatePath, "status", "Active"
        IniWrite Phase, StatePath, "status", "Phase"
        IniWrite LastKeepAlive, StatePath, "status", "LastKeepAlive"
        IniWrite NextKeepAlive, StatePath, "status", "NextKeepAlive"
        for acct in Accounts {
            st := AcctStatus.Has(acct.id) ? AcctStatus[acct.id] : (acct.enabled ? "Unbound" : "Disabled")
            IniWrite st, StatePath, "accounts", acct.id
        }
    }
}

OnGuardExit(*) {
    try {
        IniWrite 0, StatePath, "status", "Running"
        IniWrite 0, StatePath, "status", "Active"
        IniWrite "stopped", StatePath, "status", "Phase"
        if FileExist(StopFlag)
            FileDelete StopFlag
        if FileExist(KeepAliveFlag)
            FileDelete KeepAliveFlag
    }
    LogLine("Session Guard stopped.")
}

ResolveParent(dir, levels) {
    p := RTrim(dir, "\")
    Loop levels
        SplitPath p, , &p
    return p
}

IniPath() => APP_ROOT "\lib\config\settings.ini"
LogPath() => APP_ROOT "\lib\logs\session_guard_log.txt"

EnsureDir(dir) {
    if !DirExist(dir)
        DirCreate dir
}

LogLine(msg) {
    ts := FormatTime(, "HH:mm:ss")
    line := ts "  " msg "`n"
    EnsureDir(APP_ROOT "\lib\logs")
    path := APP_ROOT "\lib\logs\session_guard_log.txt"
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
