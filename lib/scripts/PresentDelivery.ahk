; ============================================================================
;  Present Delivery Macro Module (loaded by App.ahk)
;  Keybinds & settings live in lib\config\settings.ini (editable in GUI).
;  Auto-reconnect & 10m keep-alive live in lib\scripts\SessionGuard.ahk.
;  Defaults: F1 start | F2 stop | F3 close | F4 reset cal (Ctrl+F4 auto-cal)
;            F5 reload | F6 save TP | F8 pause | 1 axe slot
; ============================================================================


PD_Init() {
    global Cfg, Data, Net, St
    Cfg := LoadSettings()
    Data := BuildMapData()
    Net := BuildNetwork()
    St := {stop: false, paused: false, pausedMs: 0, turnKeyHeld: "", consecFails: 0, busy: false, pos: 0, since: 0, zoomed: false, camAngle: 0, held: Map(), delivered: 0, runT0: 0, cycleT0: 0, lastSummary: "", moveCarry: 0, cachedList: 0, frames: [], frameSeq: 0, dirReset: false, emptyHour: "", minigameDoneHour: "", lastRawHouses: 0, rawCountExact: false, axeEquipped: false, stationEmpty: false, lastListTrace: "", lastListHouses: "", ocrFailSeq: 0, lastDiscCheck: 0, lastSignalSeq: 0, houseFails: Map(), rowAlts: Map(), triedAlts: Map(), wrongNumber: 0}
    PruneFailedOcrDirs()
    SetTimer PruneFailedOcrDirs, 900000
}

StopRunAction() {
    St.stop := true
    St.paused := false
    ReleaseAll()
    Note("Stopping...")
}

ForceCloseAction(src := "") {
    St.stop := true
    St.paused := false
    SaveUiState()
    ReleaseAll()
    LogLine("Force closing script" (src != "" ? " (" src ")." : "."))
    ToolTip()
    ExitApp()
}

ReloadScriptAction() {
    SaveUiState()
    ReleaseAll()
    Reload()
}

TogglePause() {
    if !St.busy {
        Note("Nothing is running right now.")
        return
    }
    St.paused := !St.paused
    if St.paused {
        UpdateGuiStatus("paused")
        Note("PAUSED (" FormatKeyLabel(Cfg.keyPause) " = resume, " FormatKeyLabel(Cfg.keyStop) " = stop)", 0)
    } else {
        UpdateGuiStatus("running")
        Note("Resumed.", 2000)
    }
}

; ---------------------------------------------------------------- main flow --

Guarded(action) {
    if St.busy
        return
    St.busy := true
    St.stop := false
    St.paused := false
    St.pausedMs := 0
    St.lastSignalSeq := ReadGuardSignalSeq()
    ScriptRunner.WaitForGuard(30000, () => St.stop)
    ScriptRunner.SetScriptBusy("present_delivery", true, 0)
    St.turnKeyHeld := ""
    St.consecFails := 0
    St.runT0 := NowMs()
    St.frames := []
    St.frameSeq := 0
    St.dirReset := false
    St.zoomed := false
    St.lastRawHouses := 0
    hadError := false
    try {
        UpdateGuiStatus("running")
        FocusGame()
        action()
    } catch StopRun {
        Note("Stopped.")
    } catch ReconnectedRun {
        Note("Reconnected to VIP server.")
    } catch Error as err {
        CheckSessionGuardSignal()
        hadError := true
        Note("STOPPED: " err.Message, 0)
        Webhook.Event("Error", "Macro stopped by an error", err.Message, 0xED4245, true, 0, true)
        SoundBeep 400, 600
    } finally {
        St.paused := false
        St.turnKeyHeld := ""
        ReleaseAll()
        FlushFrames()
        ScriptRunner.ClearScriptState("present_delivery")
        St.busy := false
        UpdateGuiStatus(hadError ? "error" : "ready")
    }
}

class StopRun extends Error {
}

class OcrError extends Error {
}

class ReconnectedRun extends Error {
}

IsMinigameHour(hr := Integer(A_Hour)) => Mod(hr, 3) = 0

IdleSpotForMode(mode) => (NormalizeIdleMode(mode) = "snow") ? "snow" : "egg"

HourlyRun() {
    Cfg.idleMode := NormalizeIdleMode(IniRead(IniPath(), "idle", "Mode", Cfg.idleMode))
    idleLoc := IdleSpotForMode(Cfg.idleMode)
    atNormalEgg := false
    Loop {
        ResetLog()
        PruneFailedOcrDirs()
        Cfg.idleMode := NormalizeIdleMode(IniRead(IniPath(), "idle", "Mode", Cfg.idleMode))
        LogLine("Starting new run. [keep-going v9 | idle=" Cfg.idleMode "]")
        Webhook.Event("Started", "Run started", "A new delivery run has started.", 0x3BA55D, false, 5)
        St.paused := false
        St.consecFails := 0
        St.runT0 := NowMs()
        St.cycleT0 := ActiveMs()
        St.delivered := 0
        St.lastSummary := ""
        St.frames := []
        St.frameSeq := 0
        St.dirReset := false
        St.emptyHour := ""
        St.lastRawHouses := 0
        St.houseFails := Map()
        St.rowAlts := Map()
        St.triedAlts := Map()
        St.lastDiscCheck := NowMs()
        cycleHour := HourKey()
        if (Cfg.idleMode = "egg_minigame" && IsMinigameHour() && St.minigameDoneHour != cycleHour && Integer(A_Min) < 45) {
            try {
                RunMinigamePhase(&idleLoc, &atNormalEgg, cycleHour)
                cycleHour := HourKey()
                St.runT0 := NowMs()
                St.cycleT0 := ActiveMs()
            } catch StopRun {
                throw StopRun()
            } catch ReconnectedRun {
                idleLoc := ""
                atNormalEgg := false
                St.pos := 0
                St.zoomed := false
                continue
            }
        }
        if (IsMinigameHour() && Integer(A_Min) >= 45)
            St.minigameDoneHour := HourKey()
        succeeded := false
        ocrFails := 0
        reconnected := false
        try {
            atNormalEgg := false
            Loop 4 {    ; initial attempt + up to 3 walk-around & teleport retries
                try {
                    FullRun(idleLoc)
                    succeeded := true
                    break
                } catch StopRun {
                    throw StopRun()
                } catch ReconnectedRun {
                    reconnected := true
                    break
                } catch Error as err {
                    try CheckSessionGuardSignal()
                    catch StopRun {
                        throw StopRun()
                    } catch ReconnectedRun {
                        reconnected := true
                        break
                    }
                    if St.paused {
                        CheckPaused()
                        continue
                    }
                    Note("Run error (try " A_Index "/4): " err.Message, 0)
                    Webhook.Event("Error", "Run error (try " A_Index "/4)", err.Message, 0xED4245, true, 90)
                    SoundBeep 400, 500
                    ReleaseAll()
                    FlushFrames()
                    if (err is OcrError) {
                        ocrFails += 1
                        ; unreadable scroll rows are usually background interference; skip spawn re-reads and go check station
                        if (ocrFails >= 1)
                            break
                    }
                    if (A_Index >= 4)
                        break
                    idleLoc := ""
                    St.pos := 0
                    try RecoverWalkAndTeleport(A_Index)
                    catch StopRun {
                        throw StopRun()
                    } catch ReconnectedRun {
                        reconnected := true
                        break
                    } catch Error as tpErr {
                        Note("Recovery teleport failed: " tpErr.Message, 0)
                        ReleaseAll()
                    }
                }
            }
            if reconnected {
                idleLoc := ""
                atNormalEgg := false
                St.pos := 0
                St.zoomed := false
                continue
            }
            confirmedEmpty := succeeded
            minigameDue := false
            if !succeeded {
                noProgress := 0
                Loop 30 {
                    if (HourKey() != cycleHour && Cfg.idleMode = "egg_minigame" && IsMinigameHour() && St.minigameDoneHour != HourKey() && Integer(A_Min) < 45) {
                        minigameDue := true
                        Note("Minigame hour reached during station recovery - switching to Minigame phase.", 4000)
                        break
                    }
                    if (noProgress >= 5)
                        break
                    stStatus := ""
                    targetLbl := IdleLabel()
                    try {
                        Note("Checking the gift station before returning to " targetLbl " (try " (noProgress + 1) "/5)...", 0)
                        stStatus := CheckGiftStation()
                    } catch StopRun {
                        throw StopRun()
                    } catch ReconnectedRun {
                        reconnected := true
                        break
                    } catch Error as chkErr {
                        noProgress += 1
                        Note("Gift station check failed (" noProgress "/5): " chkErr.Message, 0)
                        ReleaseAll()
                        FlushFrames()
                        if (HourKey() != cycleHour && Cfg.idleMode = "egg_minigame" && IsMinigameHour() && St.minigameDoneHour != HourKey() && Integer(A_Min) < 45) {
                            minigameDue := true
                            break
                        }
                        if (noProgress < 5) {
                            St.pos := 0
                            try RecoverWalkAndTeleport(noProgress)
                            catch StopRun {
                                throw StopRun()
                            } catch ReconnectedRun {
                                reconnected := true
                                break
                            } catch Error as tpErr {
                                Note("Station recovery teleport failed: " tpErr.Message, 0)
                                ReleaseAll()
                            }
                        }
                        continue
                    }
                    if (stStatus = "empty") {
                        Note("Gift station is empty - going to " IdleLabel() ".")
                        Webhook.Event("Empty", "No gifts left", "The gift station is empty. Delivered " St.delivered " gifts this run in " FmtDuration(ActiveMs() - St.cycleT0) ".", 0x5865F2, true, 120)
                        St.stationEmpty := true
                        St.emptyHour := HourKey()
                        confirmedEmpty := true
                        break
                    }
                    if (stStatus = "list") {
                        beforeDeliv := St.delivered
                        Note("Presents found at gift station - resuming delivery cycle.")
                        St.houseFails := Map()    ; fresh attempt: do not abort on the first miss
                        try {
                            FullRun("")
                            succeeded := true
                            confirmedEmpty := true
                            break
                        } catch StopRun {
                            throw StopRun()
                        } catch ReconnectedRun {
                            reconnected := true
                            break
                        } catch Error as runErr {
                            Note("Resume cycle error: " runErr.Message, 0)
                            SoundBeep 400, 500
                            ReleaseAll()
                            FlushFrames()
                            if (St.delivered > beforeDeliv)
                                noProgress := 0
                            else
                                noProgress += 1
                        }
                    } else {
                        noProgress += 1
                        Note("Gift station status unclear (" stStatus ", " noProgress "/5) - retrying check.", 0)
                    }
                    if (HourKey() != cycleHour && Cfg.idleMode = "egg_minigame" && IsMinigameHour() && St.minigameDoneHour != HourKey() && Integer(A_Min) < 45) {
                        minigameDue := true
                        break
                    }
                    if (noProgress < 5) {
                        St.pos := 0
                        try RecoverWalkAndTeleport(noProgress)
                        catch StopRun {
                            throw StopRun()
                        } catch ReconnectedRun {
                            reconnected := true
                            break
                        } catch Error as tpErr {
                            Note("Station recovery teleport failed: " tpErr.Message, 0)
                            ReleaseAll()
                        }
                    }
                }
                if reconnected {
                    idleLoc := ""
                    St.pos := 0
                    St.zoomed := false
                    continue
                }
                if minigameDue {
                    idleLoc := ""
                    atNormalEgg := false
                    St.pos := 0
                    continue
                }
                if !confirmedEmpty {
                    ; never stay off the idle spot: could not confirm the station, so go idle anyway and retry next hour
                    targetLbl := IdleLabel()
                    Note("Could not confirm the gift station is empty - going to " targetLbl " anyway.", 0)
                    Webhook.Event("Warn", "Gift station not confirmed empty", "Could not confirm it after several checks. Going to " targetLbl " anyway; the next hourly run will check again.", 0xFAA61A, true, 300)
                }
                if !succeeded {
                    ReleaseAll()
                    ; keep trying to reach the idle spot until it works (stop key, reconnect, or the next hour interrupts)
                    Loop {
                        targetLbl := IdleLabel()
                        try {
                            idleLoc := ReturnToIdle()
                            atNormalEgg := (idleLoc = "egg")
                            St.lastSummary := FinishRunSummary(ActiveMs() - St.cycleT0, confirmedEmpty ? " (after recovery)" : " (station unconfirmed)")
                            break
                        } catch StopRun {
                            throw StopRun()
                        } catch ReconnectedRun {
                            reconnected := true
                            break
                        } catch Error as idleErr {
                            Note("Return to " targetLbl " failed (try " A_Index "): " idleErr.Message " - trying again.", 0)
                            idleLoc := ""
                            atNormalEgg := false
                            ReleaseAll()
                        }
                        if (HourKey() != cycleHour) {
                            ; the next hourly run is due: let it start instead of retrying here
                            if (St.emptyHour = "")
                                St.emptyHour := cycleHour
                            break
                        }
                        St.pos := 0
                        try RecoverWalkAndTeleport(A_Index)
                        catch StopRun {
                            throw StopRun()
                        } catch ReconnectedRun {
                            reconnected := true
                            break
                        } catch Error {
                            ReleaseAll()
                        }
                    }
                    ReleaseAll()
                } else {
                    idleLoc := IdleSpotForMode(Cfg.idleMode)
                    atNormalEgg := (idleLoc = "egg")
                }
                if reconnected {
                    idleLoc := ""
                    atNormalEgg := false
                    St.pos := 0
                    St.zoomed := false
                    continue
                }
            } else {
                idleLoc := IdleSpotForMode(Cfg.idleMode)
                atNormalEgg := (idleLoc = "egg")
            }
            doneHour := St.emptyHour != "" ? St.emptyHour : cycleHour
            WaitForNextHour(doneHour, idleLoc, St.lastSummary)
        } catch ReconnectedRun {
            idleLoc := ""
            atNormalEgg := false
            St.pos := 0
            St.zoomed := false
            continue
        }
    }
}

RunMinigamePhase(&idleLoc, &atNormalEgg, cycleHour) {
    ; 1) During :00..:03:59, hatch the normal egg until :04 so we move right before :05
    if (Integer(A_Min) < 4) {
        if (!atNormalEgg || idleLoc != "egg") {
            Loop {
                try {
                    ReturnToEgg(idleLoc != "egg" && EggVisible())
                    idleLoc := "egg"
                    atNormalEgg := true
                    break
                } catch StopRun {
                    throw StopRun()
                } catch ReconnectedRun {
                    throw ReconnectedRun()
                } catch Error as e {
                    Note("Return to normal egg before minigame failed (try " A_Index "): " e.Message, 0)
                    idleLoc := ""
                    atNormalEgg := false
                    ReleaseAll()
                }
                if (HourKey() != cycleHour || Integer(A_Min) >= 4)
                    break
                St.pos := 0
                try RecoverWalkAndTeleport(A_Index)
                catch StopRun {
                    throw StopRun()
                } catch ReconnectedRun {
                    throw ReconnectedRun()
                } catch Error {
                    ReleaseAll()
                }
            }
        }
        if (HourKey() = cycleHour && Integer(A_Min) < 4) {
            WaitUntilTarget(cycleHour, "egg", St.lastSummary, 4, 0, "Minigame Egg at :04")
            if (NormalizeIdleMode(IniRead(IniPath(), "idle", "Mode", Cfg.idleMode)) != "egg_minigame")
                return
        }
    }

    ; 2) At :04..:44, walk from Spawn to the Minigame Egg and hatch through minigame + boosts (:45)
    if (HourKey() = cycleHour && Integer(A_Min) < 45) {
        wasOnEgg := (atNormalEgg || idleLoc = "egg")
        atNormalEgg := false
        idleLoc := ""
        minigameAutoOn := false
        Loop {
            try {
                GoToMinigameEgg(wasOnEgg, false, &minigameAutoOn)
                idleLoc := "minigame"
                break
            } catch StopRun {
                throw StopRun()
            } catch ReconnectedRun {
                throw ReconnectedRun()
            } catch Error as mErr {
                wasOnEgg := false
                minigameAutoOn := false
                Note("Go to Minigame Egg failed (try " A_Index "): " mErr.Message, 0)
                ReleaseAll()
            }
            if (HourKey() != cycleHour || Integer(A_Min) >= 45)
                break
            St.pos := 0
            try RecoverWalkAndTeleport(A_Index)
            catch StopRun {
                throw StopRun()
            } catch ReconnectedRun {
                throw ReconnectedRun()
            } catch Error {
                ReleaseAll()
            }
        }
        if (HourKey() = cycleHour && Integer(A_Min) < 45) {
            WaitUntilTarget(cycleHour, "minigame", St.lastSummary, 45, 0, "presents at :45", minigameAutoOn)
        }
    }
    if (HourKey() = cycleHour && Integer(A_Min) >= 45)
        St.minigameDoneHour := cycleHour
}

RecoverWalkAndTeleport(attempt, skipWalk := false) {
    static patterns := [
        [["s", 500], ["a", 400], ["w", 300]],
        [["d", 500], ["s", 500], ["a", 400]],
        [["w", 500], ["d", 500], ["s", 550]]
    ]
    Note("Recovery #" attempt (skipWalk ? ": teleporting..." : ": quick unstuck walk and Teleport..."))
    FocusGame()
    if !skipWalk {
        seq := patterns[Mod(attempt - 1, patterns.Length) + 1]
        for step in seq {
            Tap("Space")
            Hold([step[1]])
            Nap(step[2])
            Hold([])
            Nap(50)
        }
    }
    Teleport()
}

HourKey() => FormatTime(, "yyyyMMddHH")

SecondsUntilNextHour(doneHour) {
    if (HourKey() != doneHour)
        return Max(0, 5 - Integer(A_Sec))
    return (59 - Integer(A_Min)) * 60 + (65 - Integer(A_Sec))
}

TargetReached(doneHour, targetMin := -1, targetSec := 0) {
    cur := HourKey()
    if (targetMin < 0)
        return cur != doneHour && (Integer(A_Min) > 0 || Integer(A_Sec) >= 5)
    return cur != doneHour || Integer(A_Min) > targetMin || (Integer(A_Min) = targetMin && Integer(A_Sec) >= targetSec)
}

TargetSecondsLeft(doneHour, targetMin := -1, targetSec := 0) {
    if (targetMin < 0)
        return SecondsUntilNextHour(doneHour)
    if (HourKey() != doneHour)
        return 0
    return Max(0, (targetMin * 60 + targetSec) - (Integer(A_Min) * 60 + Integer(A_Sec)))
}

WaitForNextHour(doneHour, idleLoc := "egg", summary := "") {
    WaitUntilTarget(doneHour, idleLoc, summary, -1, 0, "top of next hour")
}

WaitUntilTarget(doneHour, idleLoc := "egg", summary := "", targetMin := -1, targetSec := 0, waitDesc := "top of next hour", initialAutoOn := false) {
    loc := IsInteger(idleLoc) ? (idleLoc ? "egg" : "") : StrLower(Trim(String(idleLoc)))
    atIdle := (loc = "egg" || loc = "snow" || loc = "minigame")
    rem := TargetSecondsLeft(doneHour, targetMin, targetSec)
    nextWindowUtc := ScriptRunner.NowUtc() + rem
    ScriptRunner.SetScriptBusy("present_delivery", false, nextWindowUtc)
    if (ScriptRunner.IsRunning("session_guard") && rem < 600) {
        lastKa := ScriptRunner.LastKeepAliveUtc()
        if (lastKa = 0 || ScriptRunner.NowUtc() - lastKa >= 60) {
            LogLine("Less than 10m until next cycle (" waitDesc ") - requesting Session Guard keep-alive sweep now.")
            ScriptRunner.RequestKeepAlive()
            Sleep 300
            ScriptRunner.WaitForGuard(30000, () => St.stop)
        }
    }
    Cfg.snowStockings := IniRead(IniPath(), "idle", "SnowStockings", Cfg.snowStockings) != "0"
    locLabel := (loc = "snow") ? "at snow" : (loc = "minigame") ? "at minigame egg" : (loc = "egg") ? "at egg" : "off idle"
    Note(Format("Waiting {}: ~{}m {}s until {}. {} to stop.", locLabel, rem // 60, Mod(rem, 60), waitDesc, FormatKeyLabel(Cfg.keyStop)), 5000)
    lastTip := 0
    lastJump := NowMs()
    lastPromptCheck := 0
    lastAutoTry := initialAutoOn ? NowMs() : 0
    minigameAutoOn := initialAutoOn
    minigameAt05 := (Integer(A_Min) >= 5)
    focusedAt05 := false
    menuFailStreak := 0
    stkOpen := false
    stkRefused := false
    stkNextTry := 0
    stkLastPoll := 0
    stkLastOpenTick := 0
    stkMissCount := 0
    stkMissTick := 0
    prefix := summary != "" ? summary " | " : ""
    Loop {
        if TargetReached(doneHour, targetMin, targetSec) {
            ToolTip()
            ScriptRunner.WaitForGuard(30000, () => St.stop)
            ScriptRunner.SetScriptBusy("present_delivery", true, 0)
            if (loc = "snow" && Cfg.snowStockings) {
                Note("Closing Stockings before starting hourly delivery cycle...")
                if ScriptRunner.IsRunning("stockings")
                    ScriptRunner.Stop("stockings", 2500)
                EnsureRobloxFocus()
                if (stkOpen || PdStkHasAnyUiOpen())
                    PdStkStopAndCloseModals()
            }
            Note("Reached " waitDesc " (" FormatTime(, "HH:mm:ss") ") - starting next phase!")
            return
        }
        if (targetMin >= 0 && NormalizeIdleMode(IniRead(IniPath(), "idle", "Mode", Cfg.idleMode)) != "egg_minigame") {
            ToolTip()
            ScriptRunner.WaitForGuard(30000, () => St.stop)
            ScriptRunner.SetScriptBusy("present_delivery", true, 0)
            return
        }
        now := NowMs()
        rem := TargetSecondsLeft(doneHour, targetMin, targetSec)
        if (atIdle && !ScriptRunner.IsRunning("session_guard") && now - lastJump >= 600000) {
            lastJump := now
            FocusGame()
            Tap("Space")
            LogLine("Anti-idle jump (" locLabel ").")
        }
        if (loc = "minigame" && !ScriptRunner.IsGuardActive()) {
            if (!minigameAt05 && Integer(A_Min) >= 5) {
                minigameAt05 := true
                minigameAutoOn := false
                Webhook.lastHatchSeenAt := 0
                lastPromptCheck := 0
                lastAutoTry := 0
                menuFailStreak := 0
                if (!focusedAt05 && !PdIsGameActive()) {
                    focusedAt05 := true
                    try EnsureRobloxFocus()
                }
            }
            if (Integer(A_Min) >= 5 && now - lastPromptCheck >= 3000 && now - lastAutoTry >= 8000) {
                lastPromptCheck := now
                if Webhook.RecentHatchSeen(12000) {
                    minigameAutoOn := true
                    menuFailStreak := 0
                } else if PdIsGameActive() {
                    if Webhook.ProbeHatching() {
                        minigameAutoOn := true
                        menuFailStreak := 0
                    } else {
                        rechecked := false
                        if minigameAutoOn {
                            Nap(900)
                            if (TargetReached(doneHour, targetMin, targetSec) || !PdIsGameActive())
                                continue
                            rechecked := Webhook.ProbeHatching()
                        }
                        if rechecked {
                            minigameAutoOn := true
                            menuFailStreak := 0
                        } else {
                            lastAutoTry := NowMs()
                            if TryToggleEggAutoOpen() {
                                minigameAutoOn := true
                                menuFailStreak := 0
                                Note("Minigame Egg: Auto-open is on.", 3000)
                            } else {
                                minigameAutoOn := false
                                menuFailStreak += 1
                                LogLine("Minigame Egg: T opened Teleport menu (attempt " menuFailStreak ")...")
                                if (menuFailStreak = 3) {
                                    if NudgeOntoMinigameEgg() {
                                        minigameAutoOn := true
                                        menuFailStreak := 0
                                        Note("Minigame Egg: Auto-open is on.", 3000)
                                    }
                                } else if (menuFailStreak >= 4) {
                                    menuFailStreak := 0
                                    try GoToMinigameEgg(false, false, &minigameAutoOn)
                                }
                            }
                        }
                    }
                }
            }
        }
        if (loc = "snow" && Cfg.snowStockings && !stkRefused && !ScriptRunner.IsRunning("stockings") && !ScriptRunner.IsGuardActive()) {
            if stkOpen {
                if (now - stkLastPoll >= 2500) {
                    stkLastPoll := now
                    if PdIsGameActive() {
                        if PdStkIsStopOpeningVisible(true) {
                            stkMissCount := 0
                            stkMissTick := 0
                        } else if (now - stkLastOpenTick >= 2000) {
                            if (stkMissCount = 0) {
                                stkMissCount := 1
                                stkMissTick := now
                            } else if (now - stkMissTick >= 1500) {
                                stkOpen := false
                                stkMissCount := 0
                                stkCfg := PdLoadStockingsSettings()
                                stkNextTry := now + stkCfg.retrySec * 1000
                                LogLine("Stockings: Frozen Stocking finished opening — next check in " stkCfg.retrySec "s.")
                            }
                        }
                    }
                }
            } else if (rem > 25 && now >= stkNextTry) {
                guardSoon := ScriptRunner.IsRunning("session_guard") ? ScriptRunner.SecondsUntilNextAction("present_delivery") : -1
                if (guardSoon < 0 || guardSoon > 12) {
                    ScriptRunner.WaitForGuard(15000, () => St.stop)
                    nextWindowUtc := ScriptRunner.NowUtc() + Max(1, TargetSecondsLeft(doneHour, targetMin, targetSec))
                    ScriptRunner.SetScriptBusy("present_delivery", true, nextWindowUtc)
                    stkCfg := 0
                    res := ""
                    try res := PdStkEnsureOpening(&stkCfg)
                    finally {
                        nextWindowUtc := ScriptRunner.NowUtc() + Max(1, TargetSecondsLeft(doneHour, targetMin, targetSec))
                        ScriptRunner.SetScriptBusy("present_delivery", false, nextWindowUtc)
                    }
                    now := NowMs()
                    if (res = "opened") {
                        stkOpen := true
                        stkLastOpenTick := now
                        stkLastPoll := now
                        stkMissCount := 0
                        stkMissTick := 0
                    } else if (res = "refused") {
                        stkRefused := true
                    } else {
                        retrySec := (res = "no_start") ? (IsObject(stkCfg) ? stkCfg.retrySec : 60) : 15
                        LogLine("Stockings: could not open (" res ") — retrying in " retrySec "s.")
                        stkNextTry := now + retrySec * 1000
                    }
                }
            }
        }
        if (now - lastTip >= 15000) {
            rem := TargetSecondsLeft(doneHour, targetMin, targetSec)
            stkSuffix := (loc = "snow" && Cfg.snowStockings && stkOpen) ? " | Stockings: opening" : ""
            ToolTip prefix Format("Waiting {} for {} ({:02d}:{:02d} left){} - {} to stop", locLabel, waitDesc, rem // 60, Mod(rem, 60), stkSuffix, FormatKeyLabel(Cfg.keyStop)), 10, 10
            lastTip := now
        }
        if ((loc = "egg" || loc = "minigame") && !ScriptRunner.IsGuardActive())
            Webhook.WatchHatch()
        Nap(1000)
    }
}

FmtDuration(ms) {
    tenths := Round(Max(0, ms) / 100)
    mins := tenths // 600
    secTenths := Mod(tenths, 600)
    return Format("{}m {:02d}.{}s", mins, secTenths // 10, Mod(secTenths, 10))
}

FinishRunSummary(elapsedMs, tag := "") {
    dur := FmtDuration(elapsedMs)
    pace := St.delivered > 0 ? Format(" ({:.1f}s/gift)", Max(0, elapsedMs) / 1000 / St.delivered) : ""
    Note("Finished" tag ". Gifts delivered this run: " St.delivered " | Time: " dur pace, 0)
    return Format("Last: {} gifts in {}{}", St.delivered, dur, pace)
}

FullRun(idleLoc := "egg") {
    loc := IsInteger(idleLoc) ? (idleLoc ? NormalizeIdleMode(Cfg.idleMode) : "") : StrLower(Trim(String(idleLoc)))
    St.stationEmpty := false
    EnsureRobloxFocus()    ; must come first: reading the screen needs Roblox in front
    if (loc = "snow" || NormalizeIdleMode(Cfg.idleMode) = "snow" || PdStkIsStopOpeningVisible(true)) {
        if ScriptRunner.IsRunning("stockings")
            ScriptRunner.Stop("stockings", 2500)
        if PdStkHasAnyUiOpen() {
            Note("Closing active Stockings UI before gift cycle...")
            PdStkStopAndCloseModals()
        }
    }
    CloseTabList()    ; an open player list hides the teleport menu
    if (loc = "snow") {
        St.delivered := 0
        St.pos := 0
        ; Mega Axe stays equipped across teleports and key 1 is a toggle; do not clear St.axeEquipped here.
        ; Farming snow allows opening Teleport directly; teleport twice so snow walkspeed clears cleanly
        Note("Leaving Snow: teleport 1/2 to Christmas Event...")
        Teleport(true, false)
        Nap(250)
        Note("Leaving Snow: teleport 2/2 to Christmas Event...")
        Teleport(false, false)
    } else if (loc = "egg" || loc = "minigame") {
        St.delivered := 0
        St.pos := 0
        ; Mega Axe stays equipped across teleports and key 1 is a toggle; do not clear St.axeEquipped here.
        ; 1. walk off the egg so auto-open stops and T opens the teleport menu
        LeaveEgg()
    }

    ; 2. teleport to the event
    if !St.pos
        Teleport()

    ; 2b. equip the axe with "1" and confirm via OCR ("Equipped ... Axe")
    if !St.axeEquipped
        EquipAxe()

    ; 2c. auto-calibrate walking speed inside FullRun whenever Calibrated=0
    calVal := IniRead(IniPath(), "walk", "Calibrated", Cfg.calibrated)
    if IsNumber(calVal)
        Cfg.calibrated := Number(calVal)
    if !Cfg.calibrated
        AutoCalibrateSpeed(false)

    ; if gifts are already being carried, drop them off first
    initList := ReadList()
    if initList.Count
        DeliverAll(initList)

    ; 3. collect and deliver until the station is empty
    Loop 30 {
        if !PickUp()
            break
        DeliverAll(St.cachedList)
    }
    if (!St.stationEmpty && !NoGiftsLeft())
        throw Error("The station does not say it is empty, so I am not treating the run as finished.")
    St.emptyHour := HourKey()
    emptyMs := St.cycleT0 ? (ActiveMs() - St.cycleT0) : (NowMs() - St.runT0)
    Webhook.Event("Empty", "No gifts left", "The gift station is empty. Delivered " St.delivered " gifts this run in " FmtDuration(emptyMs) ".", 0x5865F2, true, 120)

    ; 4. return to configured idle activity (egg auto-open or snow auto-collecting)
    ReturnToIdle()
    elapsedMs := St.cycleT0 ? (ActiveMs() - St.cycleT0) : (NowMs() - St.runT0)
    St.lastSummary := FinishRunSummary(elapsedMs)
}

StationRingBias() {
    if !EnsureGdip()
        return 0
    r := GameRect()
    bx0 := Round(r.x + r.w * 0.05), by0 := Round(r.y + r.h * 0.48)
    bw := Round(r.w * 0.90), bh := Round(r.h * 0.42)
    hbm := OCR.CreateHBitmap(bx0, by0, bw, bh, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return 0
    leftCyan := 0, rightCyan := 0
    try {
        midL := Round(bw * 0.45), midR := Round(bw * 0.55)
        py := 0
        while (py < bh) {
            px := 0
            while (px < bw) {
                argb := 0
                DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", px, "int", py, "uint*", &argb)
                rC := (argb >> 16) & 0xFF, gC := (argb >> 8) & 0xFF, bC := argb & 0xFF
                if (rC <= 80 && gC >= 200 && bC >= 230) {
                    if (px < midL)
                        leftCyan += 1
                    else if (px > midR)
                        rightCyan += 1
                }
                px += 6
            }
            py += 6
        }
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
    if (leftCyan >= rightCyan + 15 && leftCyan >= 25)
        return -1
    if (rightCyan >= leftCyan + 15 && rightCyan >= 25)
        return 1
    return 0
}

; One look at the station. The "no gifts" toast is read FIRST because it can fade while the list OCR runs.
LookAtStation() {
    toastEmpty := NoGiftsLeft(true)
    list := ReadList()
    if list.Count {
        St.cachedList := list
        return "list"
    }
    return (toastEmpty || NoGiftsLeft(true)) ? "empty" : ""
}

SearchStationRing(maxSpots := 13) {
    St.cachedList := 0
    if (res := LookAtStation())
        return res
    ; sweep outward around the expected spot, trying the side with more visible cyan ring first
    side := StationRingBias() < 0 ? -1 : 1
    spots := [[8, 0], [8, -9], [-8, -9], [-8, 9], [9, 9], [19, 0], [19, -18], [0, -19], [-19, -18], [-20, 0], [-19, 18], [0, 19], [19, 18]]
    curX := 0, curY := 0
    for spot in spots {
        if (A_Index > maxSpots)
            break
        Move(spot[1] * side - curX, spot[2] - curY, false, "find_station")
        curX := spot[1] * side, curY := spot[2]
        Hold([])
        Nap(100)
        ; stay where the station answered: that is a better position fix than walking back
        if (res := LookAtStation())
            return res
    }
    return NoGiftsLeft(false) ? "empty" : "miss"
}

; Walks to the station until it actually answers (list or "no gifts"). Returns "list", "empty", "unreadable" or "miss".
GoToStation() {
    spawnTries := 0
    Loop 3 {
        attempt := A_Index
        walkBack := (attempt = 1 && St.pos && St.pos != Net.spawn
            && Dist(St.pos, Net.station) < Cfg.tpPx + Dist(Net.spawn, Net.station))
        if walkBack {
            Note("Walking back to the gift station")
            WalkRoute(St.pos, Net.station)
        } else {
            spawnTries += 1
            if (St.pos != Net.spawn)
                Teleport()
            if (!St.axeEquipped && attempt >= 2)
                EquipAxe()
            Note("Walking to the gift station (try " attempt "/3)")
            WalkStationFromSpawn()
        }
        St.pos := Net.station
        Nap(250)
        res := SearchStationRing(walkBack ? 5 : 13)    ; short sweep on the walk-first try, teleport sooner
        if (res != "miss")
            return res
        St.pos := 0    ; position unknown: forces a teleport on the next try
        if (St.lastRawHouses > 0)
            return "unreadable"
        closedTree := EnsureTreePopupClosed()
        LogLine("Gift station did not answer (try " attempt "/3" (closedTree ? ", closed Christmas Tree modal" : "") ").")
        if (!closedTree && spawnTries = 2 && Cfg.speed >= 43)
            WarnNoAxe("Missed the gift station twice.")
    }
    return "miss"
}

CheckGiftStation() {
    St.pos := 0    ; after an error the stored position cannot be trusted
    return GoToStation()
}

; Returns true once a delivery list is on screen, false when the station is empty.
PickUp() {
    St.cachedList := 0
    if St.stationEmpty
        return false
    list := ReadList()
    if list.Count {
        St.cachedList := list
        return true
    }
    if (St.lastRawHouses > 0) {
        Nap(100)
        list := ReadList()
        if list.Count {
            St.cachedList := list
            return true
        }
        if (St.lastRawHouses > 0)
            throw OcrError("Delivery list still shows unreadable house row(s) - check lib\\logs\\delivery_log.txt.")
    }
    res := GoToStation()
    if (res = "list")
        return true
    if (res = "empty") {
        St.stationEmpty := true
        return false
    }
    if (res = "unreadable")
        throw OcrError("Delivery list still shows unreadable house row(s) at station - check lib\\logs\\delivery_log.txt.")
    throw Error("Could not find the gift station.")
}

DeliverAll(initialList := 0) {
    St.cachedList := 0
    fails := Map()
    stuck := Map()    ; houses that keep rejecting: left until everything else is delivered
    Loop 8 {
        if (A_Index = 1 && initialList && initialList.Count) {
            list := initialList
            initialList := 0
        } else {
            list := ReadList()
        }
        if !list.Count {
            if (St.lastRawHouses > 0) {
                Nap(100)
                list := ReadList()
            }
            if !list.Count {
                if (St.lastRawHouses > 0)
                    throw OcrError("Some houses remain on the list but could not be read.")
                return
            }
        }
        remaining := list
        todo := Map()
        for h, c in remaining
            if !stuck.Has(h)
                todo[h] := c
        if !todo.Count
            throw OcrError("Only house(s) that keep rejecting are left: " FormatHouseList(remaining))
        walkFailed := stuck.Clone()    ; also keeps them from being tried as on-route stops
        order := PlanOrder(St.pos ? St.pos : Net.spawn, todo)
        Note("Route: " JoinHouses(order))
        for house in order {
            if !remaining.Has(house)
                continue
            count := remaining[house]
            forceTp := walkFailed.Has(house)
            res := DeliverTo(house, remaining, forceTp, walkFailed)
            if !res.done {
                ; a wrong number will not get better by teleporting, so only retry pathing misses
                if (St.wrongNumber != house) {
                    if !res.usedTp
                        LogLine("Walk-first miss on house #" house " - retrying with teleport")
                    ; retry from a fresh, known position via teleport (DeliverTo teleports when forceTp=true)
                    res := DeliverTo(house, remaining, true, walkFailed)
                }
                if !res.done {
                    ; the game did not accept this house: the number was probably misread, so try likely alternatives
                    SaveFailedOcr("house_rejected", "House #" house, St.lastListTrace, true)
                    if (alt := TryAlternates(house, remaining, walkFailed)) {
                        LogLine("Delivered at #" alt " - OCR had misread it as #" house)
                        St.consecFails := 0
                        St.delivered += count
                        remaining.Delete(house)
                        continue
                    }
                    St.consecFails += 1
                    if (St.consecFails >= 2 && Cfg.speed >= 43)
                        WarnNoAxe("Multiple houses missed in a row.")
                    fails[house] := fails.Has(house) ? fails[house] + 1 : 1
                    St.houseFails[house] := St.houseFails.Has(house) ? St.houseFails[house] + 1 : 1
                    totalFails := St.houseFails[house]
                    if (fails[house] >= 2 || totalFails >= 3) {
                        LogLine("House #" house " rejected " totalFails "x - skipping it and delivering the others first")
                        stuck[house] := true
                    }
                    St.since := 99
                    continue
                }
            }
            St.consecFails := 0
            if St.houseFails.Has(house)
                St.houseFails.Delete(house)
            St.delivered += count
            remaining.Delete(house)
        }
    }
    if ReadList().Count
        throw Error("Some houses are still on the list after several rounds.")
}

; Houses that "read" could really be, best guess first. The list is sorted by house number,
; so a candidate has to fit between the neighbouring rows.
AlternateHouses(read, remaining) {
    static swaps := Map(0, [8, 6], 1, [2, 7, 3, 4], 2, [1, 3, 7], 3, [8, 1, 2, 5, 9], 4, [1],
        5, [6, 8, 3, 9], 6, [5, 8], 7, [1, 2], 8, [3, 6, 9, 0, 5], 9, [8, 5, 3])
    static known := Map(1, 14, 10, 8, 12, 32, 16, 36)
    low := 0, high := 1000
    for h in remaining {
        if (h < read && h > low)
            low := h
        if (h > read && h < high)
            high := h
    }
    out := [], seen := Map()
    Consider(c) {
        if (c > low && c < high && c != read && Data.houses.Has(c) && !remaining.Has(c) && !seen.Has(c))
            seen[c] := true, out.Push(c)
    }
    ; 1. numbers that other OCR passes actually saw on this row
    if St.rowAlts.Has(read)
        for c in St.rowAlts[read]
            Consider(c)
    if known.Has(read)
        Consider(known[read])
    ; 2. one look-alike digit swapped (ones and tens in turn)
    ones := Mod(read, 10), tens := read // 10
    Loop 5 {
        if (A_Index <= swaps[ones].Length)
            Consider(tens * 10 + swaps[ones][A_Index])
        if (tens && A_Index <= swaps[tens].Length)
            Consider(swaps[tens][A_Index] * 10 + ones)
    }
    ; 3. a lost leading digit
    if !tens
        for t in [1, 2, 3]
            Consider(t * 10 + ones)
    return out
}

; Delivers to up to 4 alternatives. Returns the house that took the gift, or 0.
TryAlternates(house, remaining, walkFailed) {
    if !St.triedAlts.Has(house)
        St.triedAlts[house] := Map()
    tried := St.triedAlts[house]
    candidates := AlternateHouses(house, remaining)
    fresh := []
    for c in candidates
        if !tried.Has(c)
            fresh.Push(c)
    if !fresh.Length
        tried.Clear(), fresh := candidates
    for alt in fresh {
        if (A_Index > 4)
            break
        tried[alt] := true
        LogLine("House #" house " was rejected - trying #" alt)
        rows := CountListRows(&sawTitle, &sawBorder)
        rowsBefore := (sawTitle && sawBorder) ? rows : St.lastRawHouses
        res := DeliverTo(alt, 0, false, walkFailed)
        ; a wrong house is never on the list, so demand real proof: the toast or one row fewer
        if (res.done) {
            proof := ReadDeliveredToast(alt)
            if !proof {
                list := ReadList()
                if (rowsBefore > 1)
                    proof := list.Count && St.lastRawHouses = rowsBefore - 1 && !list.Has(house)
                else
                    proof := !list.Count && St.lastRawHouses = 0
            }
            if proof
                return alt
        }
        ReadList()    ; restore the row count after a rejected try
    }
    return 0
}

DeliverTo(house, remaining := 0, forceTp := false, walkFailed := 0) {
    target := Net.houseNode[house]
    walkDist := St.pos ? Dist(St.pos, target) : 1.0e9
    spawnDist := Dist(Net.spawn, target)
    tpDist := Cfg.tpPx + spawnDist
    atSpawn := (!forceTp && St.pos = Net.spawn)
    withinReset := (Cfg.resetEvery <= 0 || St.since < Cfg.resetEvery + 1)
    ; allow up to 2 extra short hops past ResetEvery when walking is much faster than teleporting
    shortSave := (Cfg.resetEvery > 0 && St.since <= Cfg.resetEvery + 2 && walkDist <= 180 && walkDist < spawnDist)
    canWalk := (!forceTp && St.pos && walkDist < tpDist && (withinReset || shortSave))
    usedTp := !canWalk
    if usedTp
        Teleport()
    else if (!atSpawn && !withinReset && Cfg.trace)
        LogLine(Format("TRACE Walk-first override past ResetEvery (since={}, walk={:.1f}, spawn={:.1f})", St.since, walkDist, spawnDist))
    Note("Delivering to house #" house " (" St.delivered " done)" ((usedTp || atSpawn) ? "" : " [walk-first]"))
    if (remaining && remaining.Count > 1)
        WalkAndCollect(target, remaining, house, walkFailed)
    else {
        WalkRoute(St.pos, target)
        St.pos := target
        St.since += 1
    }
    done := DeliverAtCurrentNode(house)
    return {done: done, usedTp: usedTp}
}

WalkAndCollect(target, remaining, mainHouse, walkFailed := 0) {
    if (St.pos = target)
        return
    path := PathTo(St.pos, target)
    stops := []
    seen := Map()
    Loop Max(0, path.Length - 2) {
        nodeId := path[A_Index + 1]
        if !Net.nodeToHouses.Has(nodeId)
            continue
        for h in Net.nodeToHouses[nodeId] {
            if (h != mainHouse && remaining.Has(h) && !seen.Has(h) && !(walkFailed && walkFailed.Has(h))) {
                seen[h] := true
                stops.Push([nodeId, h])
            }
        }
    }
    for stop in stops {
        stopNode := stop[1], stopHouse := stop[2]
        if !remaining.Has(stopHouse)
            continue
        if (St.pos != stopNode) {
            WalkRoute(St.pos, stopNode)
            St.pos := stopNode
            St.since += 1
        }
        Note("On-route stop: house #" stopHouse " (" St.delivered " done)")
        if DeliverAtCurrentNode(stopHouse) {
            St.consecFails := 0
            St.delivered += remaining[stopHouse]
            remaining.Delete(stopHouse)
            LogLine("On-route house #" stopHouse " delivered=yes")
        } else if (St.wrongNumber = stopHouse) {
            continue    ; position is fine; this house gets its own visit (and alternatives) later
        } else {
            LogLine("On-route house #" stopHouse " missed - resetting via teleport before continuing")
            if walkFailed
                walkFailed[stopHouse] := true
            Teleport()
            break
        }
    }
    if (St.pos != target) {
        WalkRoute(St.pos, target)
        St.pos := target
        St.since += 1
    }
}

; True when the red "Wrong House!" message is on screen.
WrongHouseShown() {
    pattern := "i)[vw]r[o0]n[gq9]"
    return RegExMatch(ReadArea(0.28, 0.72, 0.44, 0.17, 3).Text, pattern)
        || RegExMatch(ReadAreaSmooth(0.28, 0.72, 0.44, 0.17, 3).Text, pattern)
}

; The house number on the "E - Deliver" prompt, or 0 if it cannot be read.
PromptHouse() {
    text := ReadAreaSmooth(0.2, 0.25, 0.6, 0.55, 2).Text
    return RegExMatch(text, "is)H[o0]u[s5]e\s*#\s*(\d{1,2})[^\d]{0,8}?Deliver(?!ed)", &m) ? Integer(m[1]) : 0
}

DeliverAtCurrentNode(house) {
    St.wrongNumber := 0
    target := Net.houseNode[house]
    p := Net.pts[target]
    door := Data.houses[house]
    vx := door[1] - p[1], vy := door[2] - p[2]
    len := Sqrt(vx * vx + vy * vy)
    maxGo := (door.Length >= 4 && door[4] > 0) ? door[4] : 20
    go := Max(0, Min(len - Cfg.stopShort, maxGo))
    noTurn := (door.Length >= 3 && door[3] = 0)
    ang := noTurn ? 0 : DoorAngle(vx, vy)
    LogLine(Format("House #{} approach from {} ({:.1f},{:.1f}) -> door ({},{}) go={:.1f} ang={:.0f}", house, NodeLabel(target), p[1], p[2], door[1], door[2], go, ang))

    TurnBy(ang)
    camX := noTurn && len > 0 ? vx * go / len : 0
    camY := noTurn && len > 0 ? vy * go / len : -go
    Move(camX, camY, true, "door_" house)
    Hold([])
    CaptureFrame("door_" house)
    done := Delivered(house)

    ; at the right door (the prompt shows our number) and still refused: the number itself is wrong
    if (!done && WrongHouseShown() && PromptHouse() = house) {
        St.wrongNumber := house
        LogLine("Game says Wrong House at #" house " - OCR misread the list")
    }

    if (!done && !St.wrongNumber) {
        ; tiny centered step-in and micro-adjust only if direct approach fell barely shy
        for d in [[0, -5], [0, -5], [-6, 0], [12, 0]] {
            Move(d[1], d[2], true, "sweep_" house)
            Hold([])
            camX += d[1], camY += d[2]
            if (done := Delivered(house))
                break
        }
        CaptureFrame("after_sweep_" house)
    }
    LogLine("House #" house " delivered=" (done ? "yes" : "no"))
    if !done
        SaveFailedOcr("house_miss (delivered=no)", "House #" house, St.lastListTrace)
    Move(-camX, -camY, false, "back_" house)
    Hold([])
    TurnBy(-ang)
    FlushFrames()
    return done
}

; Signed angle in degrees (-180..180) from North (0, -1) to vector (vx, vy).
; Negative = left (counter-clockwise), Positive = right (clockwise).
DoorAngle(vx, vy) {
    static rad2deg := 180 / 3.141592653589793
    ny := -vy
    if (ny > 0)
        return ATan(vx / ny) * rad2deg
    if (ny < 0)
        return (ATan(vx / ny) + (vx >= 0 ? 3.141592653589793 : -3.141592653589793)) * rad2deg
    return vx > 0 ? 90 : (vx < 0 ? -90 : 0)
}

FaceAngle(targetDeg) {
    diff := Mod(targetDeg - St.camAngle + 540, 360) - 180
    TurnBy(diff)
    St.camAngle := targetDeg
}

TurnBy(deg) {
    if (Abs(deg) < 2)
        return
    key := deg > 0 ? "Right" : "Left"
    ms := Round(Abs(deg) * Cfg.turnMs / 90)
    Hold([])
    St.turnKeyHeld := key
    SendEvent "{" key " down}"
    try Nap(ms)
    finally {
        SendEvent "{" key " up}"
        St.turnKeyHeld := ""
    }
    St.camAngle := Mod(St.camAngle + deg + 540, 360) - 180
    Nap(10)
}

Delivered(house) {
    Loop 2 {
        SendEvent "{e down}"
        Nap(35)
        SendEvent "{e up}"
        Nap(35)
    }
    Nap(80)
    ; Fast row-count path when the scroll header and bottom border are clearly visible (prevRaw >= 2)
    prevRaw := St.lastRawHouses
    toastConfirmed := false
    if (prevRaw >= 2) {
        Loop 3 {
            cnt := CountListRows(&sawTitle, &sawBorder)
            if (!sawTitle || !sawBorder || cnt < prevRaw - 1)
                break
            if (cnt = prevRaw - 1) {
                Nap(60)
                cnt2 := CountListRows(&st2, &sb2)
                if (st2 && sb2 && cnt2 = prevRaw - 1) {
                    St.lastRawHouses := cnt2
                    St.rawCountExact := true
                    return true
                }
                break
            }
            if (A_Index < 3)
                Nap(110)
            else {
                ; Before declaring a miss, check the bottom "Delivered ... to House #X!" toast
                ; and never trust a stale fallback prevRaw without re-checking the list via OCR.
                toastConfirmed := ReadDeliveredToast(house)
                if (!toastConfirmed && St.rawCountExact)
                    return false
            }
        }
    }
    ; Fallback to full OCR confirmation when row count is ambiguous, stale, or toast matched
    if CheckHouseStillOnList(house)
        return false
    Nap(40)
    if CheckHouseStillOnList(house)
        return false
    cntAfter := CountListRows(&stA, &sbA)
    if (stA && sbA && cntAfter >= 0) {
        St.lastRawHouses := cntAfter
        St.rawCountExact := true
    } else if (St.lastRawHouses > 0) {
        St.lastRawHouses -= 1
    }
    if (Cfg.trace && toastConfirmed)
        LogLine("TRACE House #" house " confirmed via delivered toast + list OCR (rows=" St.lastRawHouses ")")
    return true
}

; Reads the bottom-center "Delivered <n> Gift(s) to House #<house>!" toast by masking
; pure-white and gold text pixels to crisp black-on-white for Windows OCR.
ReadDeliveredToast(house) {
    if !EnsureGdip()
        return false
    r := GameRect()
    rx0 := Round(r.x + r.w * 0.31), ry0 := Round(r.y + r.h * 0.75)
    w := Round(r.w * 0.38), h := Round(r.h * 0.11)
    if (w < 20 || h < 10)
        return false
    hbm := OCR.CreateHBitmap(rx0, ry0, w, h, 0, 1)
    pSrc := 0, pDst := 0, pGfx := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pSrc) || !pSrc)
        return false
    try {
        rect := Buffer(16, 0), bmd := Buffer(32, 0)
        NumPut("int", 0, "int", 0, "int", w, "int", h, rect)
        if DllCall("gdiplus\GdipBitmapLockBits", "ptr", pSrc, "ptr", rect, "uint", 3, "int", 0x26200A, "ptr", bmd)
            return false
        try {
            stride := NumGet(bmd, 8, "int")
            scan0 := NumGet(bmd, 16, "ptr")
            loop h {
                row := scan0 + (A_Index - 1) * stride
                x := 0
                while (x < w) {
                    off := row + x * 4
                    bC := NumGet(off, 0, "uchar"), gC := NumGet(off, 1, "uchar"), rC := NumGet(off, 2, "uchar")
                    isWhite := (rC >= 240 && gC >= 240 && bC >= 240)
                    isGold := (rC >= 220 && gC >= 170 && bC <= 95)
                    NumPut("uint", (isWhite || isGold) ? 0xFF000000 : 0xFFFFFFFF, off)
                    x += 1
                }
            }
        } finally {
            DllCall("gdiplus\GdipBitmapUnlockBits", "ptr", pSrc, "ptr", bmd)
        }
        pad := 16, scale := 2
        sW := Ceil(w * scale), sH := Ceil(h * scale)
        if (DllCall("gdiplus\GdipCreateBitmapFromScan0", "int", sW + pad * 2, "int", sH + pad * 2, "int", 0, "int", 0x26200A, "ptr", 0, "ptr*", &pDst) || !pDst)
            return false
        if (DllCall("gdiplus\GdipGetImageGraphicsContext", "ptr", pDst, "ptr*", &pGfx) || !pGfx)
            return false
        DllCall("gdiplus\GdipSetInterpolationMode", "ptr", pGfx, "int", 7)
        DllCall("gdiplus\GdipGraphicsClear", "ptr", pGfx, "uint", 0xFFFFFFFF)
        DllCall("gdiplus\GdipDrawImageRectRectI", "ptr", pGfx, "ptr", pSrc, "int", pad, "int", pad, "int", sW, "int", sH, "int", 0, "int", 0, "int", w, "int", h, "int", 2, "ptr", 0, "ptr", 0, "ptr", 0)
        DllCall("gdiplus\GdipDeleteGraphics", "ptr", pGfx), pGfx := 0
        txt := OCR.FromBitmap(pDst, {scale: 1}).Text
        matched := RegExMatch(txt, "i)[do0][e3c]l[i1l]v.{0,4}d.{0,26}(?:h[o0e9]u[s5][e3c]|#)\s*#?\s*(\d{1,2})\b", &m) && Integer(m[1]) = house
        if (Cfg.trace && txt != "")
            LogLine("TRACE DeliveredToast #" house " match=" (matched ? 1 : 0) " [" StrReplace(txt, "`n", " | ") "]")
        return matched
    } finally {
        if pGfx
            DllCall("gdiplus\GdipDeleteGraphics", "ptr", pGfx)
        if pDst
            DllCall("gdiplus\GdipDisposeImage", "ptr", pDst)
        if pSrc
            DllCall("gdiplus\GdipDisposeImage", "ptr", pSrc)
    }
}

CountListRows(&sawTitle := false, &sawBorder := false) {
    sawTitle := false, sawBorder := false
    if !EnsureGdip()
        return -1
    r := GameRect()
    bx0 := Round(r.x + r.w * 0.874), by0 := Round(r.y + r.h * 0.145)
    bw := Round(r.w * 0.114), bh := Round(r.h * 0.295)
    hbm := OCR.CreateHBitmap(bx0, by0, bw, bh, 0, 1)
    pBox := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBox) || !pBox)
        return -1
    bands := 0
    rect := Buffer(16, 0), bmd := Buffer(32, 0)
    NumPut("int", 0, "int", 0, "int", bw, "int", bh, rect)
    locked := false
    try {
        if DllCall("gdiplus\GdipBitmapLockBits", "ptr", pBox, "ptr", rect, "uint", 1, "int", 0x26200A, "ptr", bmd)
            return -1
        locked := true
        stride := NumGet(bmd, 8, "int")
        scan0 := NumGet(bmd, 16, "ptr")
        xStart := Round(bw * 0.05), xEnd := Round(bw * 0.86)
        scanW := xEnd - xStart + 1
        minDark := Max(4, Round(bw * 0.075)), maxDark := Max(25, Round(bw * 0.55))
        minCream := Max(10, Round(bw * 0.14))
        minTitleRed := Max(18, Round(scanW * 0.27))
        minTitleHiRed := Max(10, Round(scanW * 0.22))
        minTitleCream := Max(6, Round(scanW * 0.10))
        minScrollFill := Round(scanW * 0.72)
        borderDark := Round(scanW * 0.85)
        inBand := false, rStart := 0, titleRows := 0
        loop bh {
            py := A_Index - 1
            row := scan0 + py * stride
            dark := 0, red := 0, hiRed := 0, cream := 0
            x := xStart
            while (x <= xEnd) {
                off := row + x * 4
                bC := NumGet(off, 0, "uchar"), gC := NumGet(off, 1, "uchar"), rC := NumGet(off, 2, "uchar")
                if (0.299 * rC + 0.587 * gC + 0.114 * bC < 155)
                    dark += 1
                if (rC > gC + 40 && rC > bC + 40) {
                    red += 1
                    if (rC >= 165)
                        hiRed += 1
                }
                if (rC >= 220 && gC >= 205 && bC >= 175 && rC >= bC + 15)
                    cream += 1
                x += 1
            }
            if (!sawTitle) {
                if (red >= minTitleRed && hiRed >= minTitleHiRed && cream >= minTitleCream && (red + cream) >= minScrollFill) {
                    titleRows += 1
                    if (titleRows >= 2)
                        sawTitle := true
                } else {
                    titleRows := 0
                }
            }
            if (sawTitle && red < 5 && dark >= borderDark) {
                if (inBand && py - rStart >= 4)
                    bands += 1
                inBand := false
                if (bands > 0) {
                    sawBorder := true
                    break
                }
                sawTitle := false, titleRows := 0
            }
            isText := (sawTitle && cream >= minCream && dark >= minDark && dark < maxDark && red < 5 && (cream + dark) >= minScrollFill)
            if (isText && !inBand)
                inBand := true, rStart := py
            else if (!isText && inBand) {
                inBand := false
                if (py - rStart >= 4)
                    bands += 1
            }
        }
        if (inBand && bh - rStart >= 4)
            bands += 1
    } finally {
        if locked
            DllCall("gdiplus\GdipBitmapUnlockBits", "ptr", pBox, "ptr", bmd)
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBox)
    }
    return bands
}

CheckHouseStillOnList(house) {
    merged := Map()
    prevRaw := St.lastRawHouses
    traceLog := ""
    maxRaw := ReadListRows(merged, &traceLog, house)
    anyHeader := (maxRaw > 0)
    if merged.Has(house)
        return true
    if (maxRaw = 0 || merged.Count < maxRaw) {
        for spec in ListScanSpecs() {
            if (spec.Length >= 9 && spec[9] && maxRaw = 0)
                continue
            if (A_Index > 3 && (merged.Count >= maxRaw && maxRaw > 0))
                break
            snap := ReadListSpec(spec)
            for k, v in snap.list
                if (!merged.Has(k) && (k = house || !ShapeRejects().Has(k)))
                    merged[k] := v
            if (snap.rawHouses > maxRaw)
                maxRaw := snap.rawHouses
            if snap.sawHeader
                anyHeader := true
            if merged.Has(house)
                return true
        }
    }
    if (maxRaw > St.lastRawHouses)
        St.lastRawHouses := maxRaw
    if (prevRaw > 1 && !anyHeader && maxRaw = 0) {
        if Cfg.trace
            LogLine(Format("TRACE CheckHouse #{} blank OCR while prevRaw={}, keeping", house, prevRaw))
        return true
    }
    if (prevRaw > 2 && maxRaw < prevRaw - 2) {
        if Cfg.trace
            LogLine(Format("TRACE CheckHouse #{} partial OCR ({}/{} rows), keeping", house, maxRaw, prevRaw))
        return true
    }
    if (maxRaw > merged.Count && (!prevRaw || maxRaw >= prevRaw)) {
        if Cfg.trace
            LogLine(Format("TRACE CheckHouse #{} ambiguous (parsed {}/{} rows, prevRaw={}), keeping{}", house, merged.Count, maxRaw, prevRaw, traceLog))
        return true
    }
    return false
}

IdleLabel() => (NormalizeIdleMode(Cfg.idleMode) = "snow") ? "snow" : "the egg"

ReturnToIdle() {
    Cfg.idleMode := NormalizeIdleMode(IniRead(IniPath(), "idle", "Mode", Cfg.idleMode))
    if (Cfg.idleMode = "snow") {
        ReturnToSnow()
        return "snow"
    }
    ReturnToEgg()
    return "egg"
}

ReturnToSnow() {
    TeleportToSnow()
    StartSnowAutoCollecting()
}

TeleportToSnow() {
    TeleportToChristmasSubZone("snow")
}

TeleportToEggZone() {
    TeleportToChristmasSubZone("egg")
}

TeleportToChristmasSubZone(which := "snow") {
    isEgg := (which = "egg")
    label := isEgg ? "2027 Event" : "Snow"
    Hold([])
    EnsureRobloxFocus()
    if PdStkHasAnyUiOpen()
        PdStkStopAndCloseModals()
    CloseTabList()
    EnsureTreePopupClosed()
    EnsureElfTutelClosed()
    EnsureClassGuiClosed()
    Loop 4 {
        FocusGame()
        open := MenuOpen()
        if !open {
            Tap("t")
            Nap(420)
            open := MenuOpen()
        }
        if !open && (EnsureTreePopupClosed() || EnsureElfTutelClosed() || EnsureClassGuiClosed()) {
            Tap("t")
            Nap(320)
            open := MenuOpen()
        }
        if !open && (EggVisible() || (isEgg && A_Index >= 2)) {
            LeaveEgg()
            Tap("t")
            Nap(350)
            open := MenuOpen()
        }
        if !open {
            LogLine("Teleport menu did not open for " label " - retrying (" A_Index "/4)...")
            CaptureFrame((isEgg ? "egg" : "snow") "_tp_blocked_" A_Index)
            FlushFrames()
            Nap(250)
            continue
        }
        CaptureFrame((isEgg ? "egg" : "snow") "_tp_menu_" A_Index)
        pos := FindChristmasEventSubButton(which)
        if !pos
            pos := isEgg ? {x: Cfg.eggBtnX, y: Cfg.eggBtnY, src: "fallback"} : {x: Cfg.snowBtnX, y: Cfg.snowBtnY, src: "fallback"}
        r := GameRect()
        LogLine(Format("Clicking {} teleport ({}) at ({:.4f}, {:.4f})...", label, pos.src, pos.x, pos.y))
        ClickAt(r.x + r.w * pos.x, r.y + r.h * pos.y)
        Nap(Cfg.loadMs)
        stillOpen := MenuOpen()
        if stillOpen {
            Nap(300)
            stillOpen := MenuOpen()
        }
        if !stillOpen {
            St.pos := 0
            LogLine("Teleported to " label " zone.")
            CaptureFrame((isEgg ? "egg" : "snow") "_after_tp")
            FlushFrames()
            return
        }
        LogLine("Teleport menu still open after clicking " label " - retrying (" A_Index "/4)...")
        CaptureFrame((isEgg ? "egg" : "snow") "_tp_miss_" A_Index)
        FlushFrames()
        Tap("t")
        Nap(220)
    }
    throw Error("Could not confirm teleport to " label " after 4 tries.")
}

FindSnowballButton() {
    return FindChristmasEventSubButton("snow")
}

FindEggZoneButton() {
    return FindChristmasEventSubButton("egg")
}

; Locates the bright lime-green "Teleport" button in the Christmas Event row inside pBmp.
FindChristmasTeleportRect(pBmp, r) {
    bestY := 0, bestCnt := 0
    yStart := Round(r.h * 0.34), yEnd := Round(r.h * 0.58)
    xStart := Round(r.w * 0.48), xEnd := Round(r.w * 0.74)
    y := yStart
    while (y < yEnd) {
        cnt := 0, x := xStart
        while (x < xEnd) {
            argb := 0
            if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", y, "uint*", &argb) = 0) {
                rc := (argb >> 16) & 0xFF, gc := (argb >> 8) & 0xFF, bc := argb & 0xFF
                if (gc >= 205 && rc >= 115 && rc <= 195 && bc <= 95)
                    cnt += 1
            }
            x += 2
        }
        if (cnt > bestCnt)
            bestCnt := cnt, bestY := y
        y += 2
    }
    if (bestCnt < 12)
        return 0

    tpL := xEnd, tpR := xStart, x := xStart
    while (x < xEnd) {
        argb := 0
        if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", bestY, "uint*", &argb) = 0) {
            rc := (argb >> 16) & 0xFF, gc := (argb >> 8) & 0xFF, bc := argb & 0xFF
            if (gc >= 205 && rc >= 115 && rc <= 195 && bc <= 95) {
                if (x < tpL)
                    tpL := x
                if (x > tpR)
                    tpR := x
            }
        }
        x += 1
    }
    tpW := tpR - tpL
    if (tpW < 30)
        return 0

    tpTop := bestY, minTop := Round(r.h * 0.28)
    while (tpTop > minTop) {
        cnt := 0, x := tpL
        while (x <= tpR) {
            argb := 0
            if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", tpTop, "uint*", &argb) = 0) {
                rc := (argb >> 16) & 0xFF, gc := (argb >> 8) & 0xFF, bc := argb & 0xFF
                if (gc >= 205 && rc >= 115 && rc <= 195 && bc <= 95)
                    cnt += 1
            }
            x += 3
        }
        if (cnt < 4)
            break
        tpTop -= 2
    }

    tpBot := bestY, maxBot := Round(r.h * 0.65)
    while (tpBot < maxBot) {
        cnt := 0, x := tpL
        while (x <= tpR) {
            argb := 0
            if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", tpBot, "uint*", &argb) = 0) {
                rc := (argb >> 16) & 0xFF, gc := (argb >> 8) & 0xFF, bc := argb & 0xFF
                if (gc >= 205 && rc >= 115 && rc <= 195 && bc <= 95)
                    cnt += 1
            }
            x += 3
        }
        if (cnt < 4)
            break
        tpBot += 2
    }
    return {left: tpL, right: tpR, width: tpW, top: tpTop, bottom: tpBot, cx: (tpL + tpR) / 2, cy: (tpTop + tpBot) / 2}
}

; Finds the Christmas Event green "Teleport" button coordinates when the Teleport menu is open.
FindChristmasTeleportButton() {
    if !EnsureGdip()
        return 0
    r := GameRect()
    if (r.w < 200 || r.h < 150)
        return 0
    hbm := OCR.CreateHBitmap(r.x, r.y, r.w, r.h, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return 0
    try {
        box := FindChristmasTeleportRect(pBmp, r)
        if !box
            return 0
        return {
            x: Round(box.cx / r.w, 4),
            y: Round(box.cy / r.h, 4),
            leftFrac: box.left / r.w,
            rightFrac: box.right / r.w,
            topFrac: box.top / r.h,
            bottomFrac: box.bottom / r.h
        }
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
}

; Finds the Christmas Event green "Teleport" button, then locates the Bakery coin and either
; the white/ice-blue Snowball icon (left) or the 2027 Event icon (right).
FindChristmasEventSubButton(which := "snow") {
    if !EnsureGdip()
        return 0
    r := GameRect()
    if (r.w < 200 || r.h < 150)
        return 0
    hbm := OCR.CreateHBitmap(r.x, r.y, r.w, r.h, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return 0
    try {
        box := FindChristmasTeleportRect(pBmp, r)
        if !box
            return 0
        tpL := box.left, tpR := box.right, tpW := box.width, tpTop := box.top

        ; 3) Locate golden Bakery coin directly above the middle/right of the Teleport button
        cx0 := Round(tpL + tpW * 0.45), cx1 := tpR + 6
        cy0 := Max(0, Round(tpTop - r.h * 0.11)), cy1 := tpTop
        cSumX := 0, cSumY := 0, cHits := 0
        cMinX := cx1, cMinY := cy1, cMaxY := cy0
        y := cy0
        while (y < cy1) {
            x := cx0
            while (x < cx1) {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", y, "uint*", &argb) = 0) {
                    rc := (argb >> 16) & 0xFF, gc := (argb >> 8) & 0xFF, bc := argb & 0xFF
                    if (rc >= 145 && gc >= 85 && gc <= 205 && bc <= 80 && (rc - bc) >= 85) {
                        cSumX += x, cSumY += y, cHits += 1
                        if (x < cMinX)
                            cMinX := x
                        if (y < cMinY)
                            cMinY := y
                        if (y > cMaxY)
                            cMaxY := y
                    }
                }
                x += 1
            }
            y += 1
        }

        ; 4) Locate white/ice-blue Snowball icon directly to the left of the coin
        sbX0 := (cHits >= 20) ? Max(tpL, Round(cMinX - tpW * 0.42)) : Round(tpL + tpW * 0.25)
        sbX1 := (cHits >= 20) ? Max(sbX0 + 4, cMinX - 2) : Round(tpL + tpW * 0.52)
        sbY0 := (cHits >= 20) ? Max(0, cMinY - 3) : Max(0, Round(tpTop - r.h * 0.055))
        sbY1 := (cHits >= 20) ? Min(tpTop - 1, cMaxY + 3) : (tpTop - 2)
        sbSumX := 0, sbSumY := 0, sbHits := 0
        y := sbY0
        while (y <= sbY1) {
            x := sbX0
            while (x <= sbX1) {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", y, "uint*", &argb) = 0) {
                    rc := (argb >> 16) & 0xFF, gc := (argb >> 8) & 0xFF, bc := argb & 0xFF
                    if (rc >= 175 && gc >= 205 && bc >= 220)
                        sbSumX += x, sbSumY += y, sbHits += 1
                }
                x += 1
            }
            y += 1
        }

        if (which = "egg") {
            if (cHits >= 20 && sbHits >= 20) {
                coinCx := cSumX / cHits, coinCy := cSumY / cHits
                sbCx := sbSumX / sbHits, sbCy := sbSumY / sbHits
                dx := coinCx - sbCx
                return {x: Round((coinCx + dx) / r.w, 4), y: Round(((coinCy + sbCy) / 2) / r.h, 4), src: "auto"}
            }
            if (cHits >= 20) {
                coinCx := cSumX / cHits, coinCy := cSumY / cHits
                return {x: Round((coinCx + tpW * 0.246) / r.w, 4), y: Round(coinCy / r.h, 4), src: "coin-offset"}
            }
            return {x: Round((tpR - tpW * 0.090) / r.w, 4), y: Round((tpTop - r.h * 0.023) / r.h, 4), src: "tp-offset"}
        }

        if (sbHits >= 20)
            return {x: Round((sbSumX / sbHits) / r.w, 4), y: Round((sbSumY / sbHits) / r.h, 4), src: "auto"}
        if (cHits >= 20) {
            coinCx := cSumX / cHits
            coinCy := cSumY / cHits
            return {x: Round((coinCx - tpW * 0.246) / r.w, 4), y: Round(coinCy / r.h, 4), src: "coin-offset"}
        }
        return 0
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
}

SnowZoneDetected() {
    r := GameRect()
    scale := Min(3.0, Max(1.6, 1.8 * 1080 / r.h))
    btnTxt := ReadAreaSmooth(0.004, 0.195, 0.120, 0.095, scale).Text
    if RegExMatch(btnTxt, "i)A[uv]t[o0]|C[o0][l1]{2}[e3]ct")
        return true
    bagTxt := ReadAreaSmooth(0.36, 0.72, 0.28, 0.09, scale).Text
    return RegExMatch(bagTxt, "i)Back\s*pack") > 0
}

; Finds the top-left Auto Collecting button when standing on the snow zone.
; Sets isActiveGreen := true if the button is already bright green.
FindSnowAutoCollectButton(&isActiveGreen := false) {
    isActiveGreen := false
    r := GameRect()
    scale := Min(3.0, Max(1.6, 1.8 * 1080 / r.h))
    btnTxt := ReadAreaSmooth(0.004, 0.195, 0.120, 0.095, scale).Text
    hasOcr := RegExMatch(btnTxt, "i)A[uv]t[o0]|C[o0][l1]{2}[e3]ct") > 0
    if !EnsureGdip()
        return hasOcr ? {x: Cfg.autoCollectX, y: Cfg.autoCollectY, src: "ocr"} : 0

    bx0 := Round(r.x + r.w * 0.006), by0 := Round(r.y + r.h * 0.205)
    bw := Round(r.w * 0.088), bh := Round(r.h * 0.070)
    hbm := OCR.CreateHBitmap(bx0, by0, bw, bh, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return hasOcr ? {x: Cfg.autoCollectX, y: Cfg.autoCollectY, src: "ocr"} : 0
    try {
        redHits := 0, rSumX := 0, rSumY := 0
        greenHits := 0, gSumX := 0, gSumY := 0
        py := 0
        while (py < bh) {
            px := 0
            while (px < bw) {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", px, "int", py, "uint*", &argb) = 0) {
                    rc := (argb >> 16) & 0xFF, gc := (argb >> 8) & 0xFF, bc := argb & 0xFF
                    if (rc >= 175 && gc <= 105 && bc <= 125 && (rc - gc) >= 75)
                        redHits += 1, rSumX += px, rSumY += py
                    else if (gc >= 165 && rc <= 125 && bc <= 135 && (gc - rc) >= 55)
                        greenHits += 1, gSumX += px, gSumY += py
                }
                px += 2
            }
            py += 2
        }
        minHits := Max(60, Round((bw * bh) / 140))
        if (greenHits >= minHits && greenHits > redHits * 2 && hasOcr) {
            isActiveGreen := true
            return {x: Round((bx0 - r.x + gSumX / greenHits) / r.w, 4), y: Round((by0 - r.y + gSumY / greenHits) / r.h, 4), src: "green"}
        }
        if (redHits >= minHits && hasOcr)
            return {x: Round((bx0 - r.x + rSumX / redHits) / r.w, 4), y: Round((by0 - r.y + rSumY / redHits) / r.h, 4), src: "auto"}
        if hasOcr
            return {x: Cfg.autoCollectX, y: Cfg.autoCollectY, src: "ocr"}
        return 0
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
}

StartSnowAutoCollecting() {
    Nap(350)
    if !SnowZoneDetected() {
        Note("Walking right onto snow...")
        tWalk := ActiveMs()
        Hold(["d"])
        try {
            Loop {
                Nap(130)
                if SnowZoneDetected() {
                    Nap(150)    ; step firmly onto the snow platform past the border trigger
                    break
                }
                if (ActiveMs() - tWalk >= Cfg.snowWalkRightMs)
                    break
            }
        } finally {
            Hold([])
        }
        Nap(200)
    }
    btn := FindSnowAutoCollectButton(&isActiveGreen)
    if !btn {
        Loop 2 {
            Hold(["d"])
            try Nap(350)
            finally Hold([])
            Nap(180)
            btn := FindSnowAutoCollectButton(&isActiveGreen)
            if btn
                break
        }
    }
    if (btn && isActiveGreen) {
        LogLine("Snow Auto Collecting is already active.")
        Note("Farming Snow (Auto Collecting active).", 0)
        return
    }
    cx := btn ? btn.x : Cfg.autoCollectX
    cy := btn ? btn.y : Cfg.autoCollectY
    src := btn ? btn.src : "fallback"
    r := GameRect()
    LogLine(Format("Clicking Snow Auto Collecting ({}) at ({:.4f}, {:.4f})...", src, cx, cy))
    ClickAt(r.x + r.w * cx, r.y + r.h * cy)
    Nap(250)
    CaptureFrame("snow_auto_collect")
    FlushFrames()
    Note("Farming Snow (Auto Collecting started).", 0)
}

; --------------------------------------------- Stockings during Snow farming --

PdLoadStockingsSettings() {
    path := IniPath()
    Num(key, defVal, lo := 0, hi := 999999) {
        v := IniRead(path, "stockings", key, defVal)
        return IsNumber(v) ? Max(lo, Min(hi, Number(v))) : defVal
    }
    return {
        openAll: IniRead(path, "stockings", "OpenAll", "1") != "0",
        retrySec: Round(Num("RetrySec", 60, 10, 3600)),
        remoteBtnX: Num("RemoteBtnX", 0.095, 0.01, 0.99),
        remoteBtnY: Num("RemoteBtnY", 0.620, 0.01, 0.99),
        eventTabX: Num("EventTabX", 0.270, 0.01, 0.99),
        eventTabY: Num("EventTabY", 0.517, 0.01, 0.99),
        leftArrowX: Num("LeftArrowX", 0.399, 0.01, 0.99),
        leftArrowY: Num("LeftArrowY", 0.332, 0.01, 0.99),
        maxArrowClicks: Round(Num("MaxArrowClicks", 6, 1, 20))
    }
}

PdClickFrac(fx, fy) {
    rect := GameRect()
    ClickAt(rect.x + rect.w * fx, rect.y + rect.h * fy)
}

PdOcrBox(fx, fy, fw, fh, scale := 2.5, pad := 16) {
    rect := GameRect()
    rx := Round(rect.x + rect.w * fx), ry := Round(rect.y + rect.h * fy)
    w := Round(rect.w * fw), h := Round(rect.h * fh)
    if (w < 4 || h < 4)
        return 0
    usedScale := Min(scale, (OCR.MaxImageDimension - 64) / Max(w, h))
    obj := ReadAreaSmooth(fx, fy, fw, fh, scale, 0, 1.0, 7, pad)
    return {obj: obj, rx: rx, ry: ry, cx: rect.x, cy: rect.y, cw: rect.w, ch: rect.h, sc: usedScale, pad: pad}
}

PdFindColorCenter(fx, fy, fw, fh, pred, minHits := 80) {
    if !EnsureGdip()
        return 0
    rect := GameRect()
    rx := Round(rect.x + rect.w * fx), ry := Round(rect.y + rect.h * fy)
    rw := Max(2, Round(rect.w * fw)), rh := Max(2, Round(rect.h * fh))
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
                    rc := (argb >> 16) & 0xFF, gc := (argb >> 8) & 0xFF, bc := argb & 0xFF
                    if pred(rc, gc, bc)
                        sumX += x, sumY += y, hits += 1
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
    return {x: Round((rx + sumX / hits - rect.x) / rect.w, 4), y: Round((ry + sumY / hits - rect.y) / rect.h, 4)}
}

PdStkMoveWiggle(fx, fy) {
    rect := GameRect()
    x := Round(rect.x + rect.w * fx), y := Round(rect.y + rect.h * fy)
    MouseMove x, y, 0
    Nap(20)
    MouseMove 2, 2, 0, "R"
    Nap(15)
    MouseMove -2, -2, 0, "R"
    Nap(25)
}

PdStkDragClientFrac(fx0, fy0, fx1, fy1, steps := 10) {
    rect := GameRect()
    x0 := Round(rect.x + rect.w * fx0), y0 := Round(rect.y + rect.h * fy0)
    x1 := Round(rect.x + rect.w * fx1), y1 := Round(rect.y + rect.h * fy1)
    PdStkMoveWiggle(fx0, fy0)
    Click "Down"
    try {
        Nap(40)
        Loop steps {
            t := A_Index / steps
            MouseMove Round(x0 + (x1 - x0) * t), Round(y0 + (y1 - y0) * t), 0
            Nap(18)
        }
        Nap(35)
    } finally {
        Click "Up"
    }
}

PdStkFindStopOpeningPill(rect, &dbg := "") {
    dbg := ""
    if (rect.w < 100 || rect.h < 100 || !EnsureGdip())
        return 0
    rx := Round(rect.x + rect.w * 0.39), ry := Round(rect.y + rect.h * 0.925)
    rw := Max(4, Round(rect.w * 0.22)), rh := Max(4, Round(rect.h * 0.065))
    hbm := OCR.CreateHBitmap(rx, ry, rw, rh, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return 0
    try {
        step := Max(2, Round(rw / 90))
        rose := 0, white := 0, stroke := 0, tot := 0
        sumX := 0, sumY := 0, minX := rw, maxX := 0
        y := 0
        while (y < rh) {
            x := 0
            while (x < rw) {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", y, "uint*", &argb) = 0) {
                    rc := (argb >> 16) & 0xFF, gc := (argb >> 8) & 0xFF, bc := argb & 0xFF
                    tot += 1
                    if (rc >= 200 && gc <= 80 && bc >= 35 && bc <= 115 && (bc - gc) >= 18) {
                        rose += 1, sumX += x, sumY += y
                        if (x < minX)
                            minX := x
                        if (x > maxX)
                            maxX := x
                    } else if (rc >= 235 && gc >= 235 && bc >= 235) {
                        white += 1
                    } else if (rc >= 55 && rc <= 120 && gc <= 25 && bc >= 5 && bc <= 40) {
                        stroke += 1
                    }
                }
                x += step
            }
            y += step
        }
        if (tot < 50)
            return 0
        rFrac := rose / tot, wFrac := white / tot, sFrac := stroke / tot
        span := rose > 0 ? (maxX - minX) / rect.w : 0.0
        dbg := Format("pill r={:.1f}% w={:.1f}% s={:.1f}% span={:.3f}", rFrac * 100, wFrac * 100, sFrac * 100, span)
        if (rFrac >= 0.14 && wFrac >= 0.04 && sFrac >= 0.08 && span >= 0.12) {
            px := rx + sumX / rose
            py := ry + sumY / rose
            return {x: (px - rect.x) / rect.w, y: (py - rect.y) / rect.h, src: "pill"}
        }
        return 0
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
}

PdStkFindStopOpeningButton(&dbg := "", fastOnly := false) {
    dbg := ""
    if !PdIsGameActive()
        return 0
    rect := GameRect()
    pillDbg := ""
    pill := PdStkFindStopOpeningPill(rect, &pillDbg)
    if IsObject(pill)
        return pill
    passes := fastOnly ? [[3.0, 20]] : [[3.0, 20], [2.5, 16], [3.5, 22]]
    for pass in passes {
        res := PdOcrBox(0.36, 0.92, 0.28, 0.08, pass[1], pass[2])
        if !IsObject(res)
            continue
        txt := Trim(RegExReplace(res.obj.Text, "[\r\n]+", " "))
        if (dbg = "" && txt != "")
            dbg := SubStr(txt, 1, 50)
        if !RegExMatch(txt, "i)(?:stop\s*open[il1]n|\bstop\b.*open|\bopen[il1]ng\b)")
            continue
        for w in res.obj.Words {
            if RegExMatch(w.Text, "i)(?:stop|open)") {
                br := w.BoundingRect
                px := res.rx + (br.x + br.w / 2 - res.pad) / res.sc
                py := res.ry + (br.y + br.h / 2 - res.pad) / res.sc
                return {x: (px - res.cx) / res.cw, y: (py - res.cy) / res.ch, src: pass[1] = 3.0 ? "ocr3" : (pass[1] = 2.5 ? "ocr" : "ocr35")}
            }
        }
        return {x: 0.48, y: 0.96, src: "fallback"}
    }
    if (pillDbg != "")
        dbg := (dbg != "" ? dbg " | " : "") pillDbg
    return 0
}

PdStkIsStopOpeningVisible(fastOnly := false) {
    dbg := ""
    return IsObject(PdStkFindStopOpeningButton(&dbg, fastOnly))
}

PdStkIsRemoteMachinesOpen(&matchSrc := "") {
    matchSrc := ""
    txt := ReadAreaSmooth(0.29, 0.20, 0.42, 0.51, 2.0, 0, 1.0, 7, 16).Text
    if RegExMatch(txt, "i)(?:remote\s*[.,\-_]?\s*mach|winter\s*shop|wint[e3o]r\s*(?:rewards|tickets)|christmas\s*(?:backpack|tree|prestige)|bakery\s*(?:helper|index)|cookies\s*for\s*rewards|st[o0]ck[il1]n|get\s*e[l1]v|elf\s*craft|craft\s*your\s*e[l1]v|santa\s*pass)", &m) {
        matchSrc := "ocr:" m[0]
        return true
    }
    if IsObject(PdStkFindScrollbarThumb()) {
        greenBtn := PdFindColorCenter(0.575, 0.28, 0.108, 0.41,
            (rc, gc, bc) => (gc >= 200 && bc <= 95 && rc >= 90 && rc <= 195), 120)
        if IsObject(greenBtn) {
            matchSrc := "thumb+green"
            return true
        }
    }
    return false
}

PdStkIsEventTabActive() {
    txt := ReadAreaSmooth(0.29, 0.23, 0.42, 0.48, 2.0, 0, 1.0, 7, 16).Text
    return RegExMatch(txt, "i)(?:winter\s*shop|wint[e3o]r\s*(?:rewards|tickets)|christmas\s*(?:backpack|tree|prestige)|bakery\s*(?:helper|index)|cookies\s*for\s*rewards|st[o0]ck[il1]n|get\s*e[l1]v|elf\s*craft|craft\s*your\s*e[l1]v|santa\s*pass)") > 0
}

PdStkIsModalOpen() {
    lblTxt := ReadAreaSmooth(0.32, 0.56, 0.36, 0.07, 2.5, 0, 1.0, 7, 16).Text
    if RegExMatch(lblTxt, "i)open\s*(?:1|all)")
        return true
    hdrTxt := ReadAreaSmooth(0.28, 0.295, 0.44, 0.14, 2.5, 0, 1.0, 7, 20).Text
    return RegExMatch(hdrTxt, "i)(?:fr[o0]z[e3]n|st[o0]ck[il1]n|get\s*e[l1]v|better\s*st[o0]ck)") > 0
}

PdStkReadBannerText() {
    txt := Trim(RegExReplace(ReadAreaSmooth(0.30, 0.302, 0.40, 0.062, 2.5, 0, 1.0, 7, 20).Text, "[\r\n]+", " "))
    if RegExMatch(txt, "i)fr[o0]z[e3]n")
        return txt
    txt2 := Trim(RegExReplace(ReadAreaSmooth(0.30, 0.302, 0.40, 0.062, 3.0, 0, 1.0, 7, 20).Text, "[\r\n]+", " "))
    if RegExMatch(txt2, "i)fr[o0]z[e3]n")
        return txt2
    return txt != "" ? txt : txt2
}

PdStkIsRewardBannerVisible() {
    txt := ReadAreaSmooth(0.16, 0.30, 0.68, 0.42, 1.5, 0, 1.0, 7, 16).Text
    hits := 0
    for pat in ["i)\be[l1]f\b", "i)\brare\b", "i)\bep[il1]c\b", "i)candy\s*can", "i)ornament", "i)legendary", "i)myth[il1]c"] {
        if RegExMatch(txt, pat)
            hits += 1
    }
    return hits >= 2
}

PdStkHasAnyUiOpen() {
    if !PdIsGameActive()
        return false
    return PdStkIsStopOpeningVisible(true) || PdStkIsModalOpen() || PdStkIsRemoteMachinesOpen()
}

PdStkCloseModal(skipCheck := false) {
    if (!skipCheck && !PdStkIsModalOpen())
        return
    PdClickFrac(0.706, 0.275)
    Nap(140)
    if PdStkIsModalOpen() {
        xBtn := PdFindColorCenter(0.675, 0.240, 0.065, 0.070, (rc, gc, bc) => (rc >= 200 && gc <= 80 && bc <= 80), 40)
        if xBtn {
            PdClickFrac(xBtn.x, xBtn.y)
            Nap(140)
        }
    }
}

PdStkCloseRemoteMachines(stkCfg, skipCheck := false) {
    if (!skipCheck && !PdStkIsRemoteMachinesOpen())
        return
    xBtn := PdFindColorCenter(0.650, 0.190, 0.130, 0.135, (rc, gc, bc) => (rc >= 200 && gc <= 80 && bc <= 80), 40)
    if xBtn {
        LogLine(Format("Stockings: closing Remote Machines (red X) at ({:.4f}, {:.4f}).", xBtn.x, xBtn.y))
        PdClickFrac(xBtn.x, xBtn.y)
    } else {
        LogLine("Stockings: closing Remote Machines (toggle Remote button).")
        PdClickFrac(stkCfg.remoteBtnX, stkCfg.remoteBtnY)
    }
    Nap(140)
}

; Stops active Stockings opening, waits out any Elf reward overlay wave, and closes Stockings & Remote modals.
PdStkStopAndCloseModals() {
    stkCfg := PdLoadStockingsSettings()
    didStop := false
    EnsureRobloxFocus()
    Loop 3 {
        passActed := false
        Loop 4 {
            stopDbg := ""
            pt := PdStkFindStopOpeningButton(&stopDbg, false)
            if !IsObject(pt)
                break
            LogLine(Format("Stockings: clicking Stop Opening ({}) at ({:.4f}, {:.4f})...", pt.src, pt.x, pt.y))
            PdClickFrac(pt.x, pt.y)
            didStop := true
            passActed := true
            Nap(250)
        }
        if PdStkIsRewardBannerVisible() {
            passActed := true
            LogLine("Stockings: Elf reward overlay visible — waiting for it to clear...")
            tWait := ActiveMs() + 6000
            while (ActiveMs() < tWait && PdStkIsRewardBannerVisible()) {
                dbg2 := ""
                pt2 := PdStkFindStopOpeningButton(&dbg2, true)
                if IsObject(pt2) {
                    LogLine(Format("Stockings: clicking Stop Opening ({}) during overlay at ({:.4f}, {:.4f})...", pt2.src, pt2.x, pt2.y))
                    PdClickFrac(pt2.x, pt2.y)
                    didStop := true
                }
                Nap(250)
            }
        }
        if PdStkIsModalOpen() {
            LogLine("Stockings: closing Stockings modal (pass " A_Index "/3).")
            PdStkCloseModal(true)
            didStop := true
            passActed := true
        }
        if PdStkIsRemoteMachinesOpen() {
            PdStkCloseRemoteMachines(stkCfg, true)
            didStop := true
            passActed := true
        }
        if !passActed {
            if !didStop
                break
            Nap(80)
            if (!PdStkIsStopOpeningVisible() && !PdStkIsModalOpen() && !PdStkIsRemoteMachinesOpen() && !PdStkIsRewardBannerVisible())
                break
        } else {
            Nap(120)
        }
    }
    return didStop
}

PdStkFindScrollbarThumb() {
    if !EnsureGdip()
        return 0
    rect := GameRect()
    xStart := Round(rect.w * 0.690), xEnd := Round(rect.w * 0.703)
    yStart := Round(rect.h * 0.340), yEnd := Round(rect.h * 0.695)
    rx := rect.x + xStart, ry := rect.y + yStart
    rw := Max(4, xEnd - xStart + 1), rh := Max(4, yEnd - yStart + 1)
    hbm := OCR.CreateHBitmap(rx, ry, rw, rh, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return 0
    try {
        minRun := Max(10, Round(rect.h * 0.030))
        minRowDark := Max(4, Round(rect.w * 0.006))
        bestY0 := -1, bestY1 := -1, bestLen := 0
        curY0 := -1, curY1 := -1, sumX := 0, totalHits := 0
        bestSumX := 0, bestHits := 0
        y := 0
        while (y < rh) {
            rowDark := 0, rowSumX := 0, x := 0
            while (x < rw) {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", y, "uint*", &argb) = 0) {
                    rc := (argb >> 16) & 0xFF, gc := (argb >> 8) & 0xFF, bc := argb & 0xFF
                    if (rc < 45 && gc < 45 && bc < 55)
                        rowDark += 1, rowSumX += x
                }
                x += 1
            }
            if (rowDark >= minRowDark) {
                if (curY0 < 0)
                    curY0 := y, sumX := 0, totalHits := 0
                curY1 := y, sumX += rowSumX, totalHits += rowDark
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
        fx := (xStart + bestSumX / bestHits) / rect.w
        fy0 := (yStart + bestY0) / rect.h
        fy1 := (yStart + bestY1) / rect.h
        return {x: Round(fx, 4), y: Round((fy0 + fy1) / 2, 4), y0: Round(fy0, 4), y1: Round(fy1, 4)}
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
}

PdStkCountRedIconPixels(fx, fy, fw, fh) {
    if !EnsureGdip()
        return 0
    rect := GameRect()
    x0 := Round(rect.x + rect.w * fx), y0 := Round(rect.y + rect.h * fy)
    w := Max(2, Round(rect.w * fw)), h := Max(2, Round(rect.h * fh))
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
                    rc := (argb >> 16) & 0xFF, gc := (argb >> 8) & 0xFF, bc := argb & 0xFF
                    if (rc >= 190 && gc <= 80 && bc <= 80)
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

PdStkFindOpenButton() {
    res := PdOcrBox(0.31, 0.30, 0.28, 0.40, 2.5, 16)
    directY := -1, bakeryIndexY := -1, elfCraftingY := -1
    if IsObject(res) {
        for lineObj in res.obj.Lines {
            if (lineObj.Words.Length = 0)
                continue
            lineTxt := ""
            sumY := 0
            for wd in lineObj.Words {
                lineTxt .= wd.Text " "
                sumY += wd.y + wd.h / 2
            }
            lineTxt := Trim(lineTxt)
            fy := (res.ry + (sumY / lineObj.Words.Length - res.pad) / res.sc - res.cy) / res.ch
            if (directY < 0 && RegExMatch(lineTxt, "i)(?:st[o0]ck[il1]n|get\s*e[l1]v)") && fy >= 0.29 && fy <= 0.69)
                directY := fy
            if (bakeryIndexY < 0 && RegExMatch(lineTxt, "i)baker[yv]\s*[il1]ndex|cookies\s*for\s*rewards"))
                bakeryIndexY := fy
            if (elfCraftingY < 0 && RegExMatch(lineTxt, "i)e[l1]f\s*craft|craft\s*your\s*e[l1]v"))
                elfCraftingY := fy
        }
    }
    candY := -1, src := ""
    if (directY >= 0)
        candY := directY, src := "ocr-stockings"
    else if (bakeryIndexY >= 0 && elfCraftingY > bakeryIndexY + 0.10)
        candY := (bakeryIndexY + elfCraftingY) / 2, src := "ocr-between"
    else if (bakeryIndexY >= 0 && bakeryIndexY >= 0.29 && bakeryIndexY <= 0.58)
        candY := bakeryIndexY + 0.088, src := "ocr-below-bakery"
    else if (elfCraftingY >= 0 && elfCraftingY >= 0.39 && elfCraftingY <= 0.69)
        candY := elfCraftingY - 0.086, src := "ocr-above-elf"
    if (candY >= 0.29 && candY <= 0.68) {
        greenBtn := PdFindColorCenter(0.575, Max(0.28, candY - 0.032), 0.108, 0.064,
            (rc, gc, bc) => (gc >= 200 && bc <= 95 && rc >= 90 && rc <= 195), 120)
        if greenBtn
            return {x: greenBtn.x, y: greenBtn.y, src: src}
    }
    for slotY in [0.640, 0.560, 0.480, 0.400] {
        if (PdStkCountRedIconPixels(0.325, slotY - 0.025, 0.036, 0.055) >= 55) {
            greenBtn := PdFindColorCenter(0.575, slotY - 0.030, 0.108, 0.060,
                (rc, gc, bc) => (gc >= 200 && bc <= 95 && rc >= 90 && rc <= 195), 120)
            if greenBtn
                return {x: greenBtn.x, y: greenBtn.y, src: "icon-fallback"}
        }
    }
    return 0
}

PdStkFindLeftArrow(stkCfg) {
    fallback := {x: stkCfg.leftArrowX, y: stkCfg.leftArrowY, src: "fallback"}
    if !EnsureGdip()
        return fallback
    rect := GameRect()
    rx := Round(rect.x + rect.w * 0.295), ry := Round(rect.y + rect.h * 0.312)
    rw := Max(4, Round(rect.w * 0.220)), rh := Max(4, Round(rect.h * 0.042))
    hbm := OCR.CreateHBitmap(rx, ry, rw, rh, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return fallback
    try {
        inCluster := false, gap := 0
        sumX := 0, sumY := 0, hits := 0
        x := 0
        while (x < rw) {
            colHits := 0, colSumY := 0, y := 0
            while (y < rh) {
                argb := 0
                if (DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBmp, "int", x, "int", y, "uint*", &argb) = 0) {
                    rc := (argb >> 16) & 0xFF, gc := (argb >> 8) & 0xFF, bc := argb & 0xFF
                    if (rc >= 235 && gc >= 235 && bc >= 235)
                        colHits += 1, colSumY += y
                }
                y += 1
            }
            if (colHits > 0) {
                inCluster := true
                gap := 0
                sumX += x * colHits, sumY += colSumY, hits += colHits
            } else if inCluster {
                gap += 1
                if (gap >= 4)
                    break
            }
            x += 1
        }
        if (hits >= 18) {
            ax := (rx + sumX / hits - rect.x) / rect.w
            ay := (ry + sumY / hits - rect.y) / rect.h
            if (ax >= 0.30 && ax <= 0.50 && ay >= 0.30 && ay <= 0.36)
                return {x: Round(ax, 4), y: Round(ay, 4), src: "auto"}
        }
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
    return fallback
}

PdStkEnsureFrozenSelected(stkCfg) {
    txt := PdStkReadBannerText()
    if RegExMatch(txt, "i)fr[o0]z[e3]n")
        return true
    if (Trim(txt) = "") {
        Nap(250)
        txt := PdStkReadBannerText()
        if RegExMatch(txt, "i)fr[o0]z[e3]n")
            return true
    }
    maxClicks := stkCfg.maxArrowClicks
    startTxt := txt != "" ? txt : "<blank>"
    Loop maxClicks {
        arrow := PdStkFindLeftArrow(stkCfg)
        LogLine(Format("Stockings: banner [{}] != Frozen. Clicking <- {}/{} ({}) at ({:.4f}, {:.4f}).", txt != "" ? txt : "<blank>", A_Index, maxClicks, arrow.src, arrow.x, arrow.y))
        PdClickFrac(arrow.x, arrow.y)
        Nap(420)
        txt := PdStkReadBannerText()
        if RegExMatch(txt, "i)fr[o0]z[e3]n") {
            LogLine("Stockings: confirmed Frozen Stocking after " A_Index " left click(s).")
            try Webhook.Event("StockingsArrowFix", "Stockings: Corrected to Frozen", Format("Saw '{}', clicked <- {} time(s), confirmed '{}'.", startTxt, A_Index, txt), 0x3498DB, false, 15)
            return true
        }
        if (Trim(txt) = "") {
            Nap(250)
            txt := PdStkReadBannerText()
            if RegExMatch(txt, "i)fr[o0]z[e3]n") {
                try Webhook.Event("StockingsArrowFix", "Stockings: Corrected to Frozen", Format("Saw '{}', clicked <- {} time(s), confirmed '{}'.", startTxt, A_Index, txt), 0x3498DB, false, 15)
                return true
            }
        }
    }
    LogLine("ERROR: Still not Frozen Stocking after " maxClicks " left clicks (last [" txt "]) — refusing to open.")
    try Webhook.Event("StockingsRefused", "Stockings: Refused non-Frozen!", Format("Started on '{}', hit <- {} time(s), last read '{}'.", startTxt, maxClicks, txt != "" ? txt : "<blank>"), 0xED4245, true, 0, true)
    return false
}

PdStkClickOpenRow() {
    hit := PdStkFindOpenButton()
    if hit {
        LogLine(Format("Stockings: found Open ({}) at ({:.4f}, {:.4f}).", hit.src, hit.x, hit.y))
        PdClickFrac(hit.x, hit.y)
        return true
    }
    if (!PdStkIsRemoteMachinesOpen() && !PdStkFindScrollbarThumb()) {
        Nap(150)
        if (!PdStkIsRemoteMachinesOpen() && !PdStkFindScrollbarThumb()) {
            LogLine("WARNING: Remote Machines not open before scroll.")
            CaptureFrame("snow_stk_remote_closed")
            FlushFrames()
            return false
        }
    }
    thumbBefore := PdStkFindScrollbarThumb()
    PdStkMoveWiggle(0.48, 0.50)
    Loop 5 {
        Click "WheelDown"
        Nap(35)
    }
    Nap(180)
    hit := PdStkFindOpenButton()
    if hit {
        LogLine(Format("Stockings: found Open ({}) at ({:.4f}, {:.4f}) after wheel scroll.", hit.src, hit.x, hit.y))
        PdClickFrac(hit.x, hit.y)
        return true
    }
    thumbAfter := PdStkFindScrollbarThumb()
    if (thumbBefore && thumbAfter && thumbAfter.y > thumbBefore.y + 0.015) {
        Loop 4 {
            if (!PdStkIsRemoteMachinesOpen() && !PdStkFindScrollbarThumb()) {
                Nap(200)
                if (!PdStkIsRemoteMachinesOpen() && !PdStkFindScrollbarThumb())
                    return false
            }
            PdStkMoveWiggle(0.48, 0.50)
            Loop 5 {
                Click "WheelDown"
                Nap(40)
            }
            Nap(220)
            hit := PdStkFindOpenButton()
            if hit {
                LogLine(Format("Stockings: found Open ({}) at ({:.4f}, {:.4f}) after wheel {}.", hit.src, hit.x, hit.y, A_Index))
                PdClickFrac(hit.x, hit.y)
                return true
            }
        }
    }
    if (!PdStkIsRemoteMachinesOpen() && !PdStkFindScrollbarThumb()) {
        Nap(200)
        if (!PdStkIsRemoteMachinesOpen() && !PdStkFindScrollbarThumb()) {
            LogLine("WARNING: Remote Machines closed before scrollbar drag.")
            CaptureFrame("snow_stk_remote_closed")
            FlushFrames()
            return false
        }
    }
    thumb := PdStkFindScrollbarThumb()
    if thumb {
        LogLine(Format("Stockings: dragging scrollbar thumb ({:.4f}, {:.4f}) -> 0.675.", thumb.x, thumb.y))
        PdStkDragClientFrac(thumb.x, thumb.y, thumb.x, 0.675, 10)
        Nap(280)
        hit := PdStkFindOpenButton()
        if hit {
            LogLine(Format("Stockings: found Open ({}) at ({:.4f}, {:.4f}) after scrollbar drag.", hit.src, hit.x, hit.y))
            PdClickFrac(hit.x, hit.y)
            return true
        }
        thumb2 := PdStkFindScrollbarThumb()
        if (thumb2 && thumb2.y < 0.64) {
            PdStkDragClientFrac(thumb2.x, thumb2.y, thumb2.x, 0.700, 10)
            Nap(280)
            hit := PdStkFindOpenButton()
            if hit {
                LogLine(Format("Stockings: found Open ({}) at ({:.4f}, {:.4f}) after 2nd scrollbar drag.", hit.src, hit.x, hit.y))
                PdClickFrac(hit.x, hit.y)
                return true
            }
        }
    }
    rowTxt := Trim(RegExReplace(ReadAreaSmooth(0.29, 0.23, 0.42, 0.48, 2.0, 0, 1.0, 7, 16).Text, "[\r\n]+", " | "))
    LogLine("WARNING: Could not locate Stockings row in Remote Machines (OCR=[" SubStr(rowTxt, 1, 140) "]).")
    CaptureFrame("snow_stk_row_miss")
    FlushFrames()
    return false
}

PdStkEnsureOpening(&stkCfgOut := 0) {
    stkCfg := PdLoadStockingsSettings()
    stkCfgOut := stkCfg
    EnsureRobloxFocus()

    if PdStkIsStopOpeningVisible(false) {
        if PdStkIsModalOpen()
            PdStkCloseModal(true)
        if PdStkIsRemoteMachinesOpen()
            PdStkCloseRemoteMachines(stkCfg, true)
        return "opened"
    }

    if !PdStkIsModalOpen() {
        ClickRemote() {
            Loop 3 {
                LogLine(Format("Stockings: clicking Remote button at ({:.4f}, {:.4f})...", stkCfg.remoteBtnX, stkCfg.remoteBtnY))
                PdClickFrac(stkCfg.remoteBtnX, stkCfg.remoteBtnY)
                tEnd := ActiveMs() + 1400
                while (ActiveMs() < tEnd) {
                    Nap(80)
                    if PdStkIsRemoteMachinesOpen()
                        return true
                }
            }
            return false
        }
        SelectEvent() {
            Loop 2 {
                LogLine(Format("Stockings: clicking Event tab at ({:.4f}, {:.4f})...", stkCfg.eventTabX, stkCfg.eventTabY))
                PdClickFrac(stkCfg.eventTabX, stkCfg.eventTabY)
                Nap(250)
                if PdStkIsEventTabActive()
                    return true
            }
            return false
        }

        rmSrc := ""
        if !PdStkIsRemoteMachinesOpen(&rmSrc) {
            if !ClickRemote() {
                LogLine("WARNING: Could not open Remote Machines while farming Snow.")
                return "no_remote"
            }
        } else if Cfg.trace {
            LogLine("TRACE RemoteMachines detected (" rmSrc ").")
        }
        if !PdStkIsEventTabActive() {
            if (!SelectEvent() && !PdStkFindScrollbarThumb()) {
                LogLine("Stockings: Event tab inactive — clicking Remote button to ensure menu is open...")
                if !ClickRemote() {
                    LogLine("WARNING: Could not open Remote Machines while farming Snow.")
                    return "no_remote"
                }
                if !PdStkIsEventTabActive()
                    SelectEvent()
            }
        }
        if !PdStkClickOpenRow() {
            PdStkCloseRemoteMachines(stkCfg)
            return "no_row"
        }
        tModal := ActiveMs() + 2500
        sawModal := false
        while (ActiveMs() < tModal) {
            if PdStkIsModalOpen() {
                Nap(120)
                sawModal := true
                break
            }
            Nap(60)
        }
        if !sawModal {
            LogLine("WARNING: Stockings modal did not open after clicking Open.")
            CaptureFrame("snow_stk_modal_miss")
            FlushFrames()
            PdStkCloseRemoteMachines(stkCfg)
            return "no_modal"
        }
    }

    if !PdStkEnsureFrozenSelected(stkCfg) {
        PdStkCloseModal(true)
        PdStkCloseRemoteMachines(stkCfg)
        return "refused"
    }

    if stkCfg.openAll {
        hit := PdFindColorCenter(0.502, 0.618, 0.145, 0.068, (rc, gc, bc) => (rc >= 215 && gc >= 165 && bc <= 85), 150)
        bx := hit ? hit.x : 0.5713, by := hit ? hit.y : 0.6495
        LogLine(Format("Stockings: clicking Open All ({}) at ({:.4f}, {:.4f})...", hit ? "auto" : "fallback", bx, by))
        PdClickFrac(bx, by)
        started := false
        tEnd := ActiveMs() + 2200
        while (ActiveMs() < tEnd) {
            if PdStkIsStopOpeningVisible(true) {
                started := true
                break
            }
            Nap(60)
        }
        if !started
            started := PdStkIsStopOpeningVisible(false)
        if !started {
            LogLine("WARNING: Stockings Open All did not start (probably not enough stockings/coins yet) — retrying in " stkCfg.retrySec "s.")
            try Webhook.Event("StockingsNoStart", "Stockings: Open All did not start", "'Stop Opening' never appeared while farming Snow (probably not enough coins yet).", 0xFAA61A, false, 120)
            PdStkCloseModal(true)
            PdStkCloseRemoteMachines(stkCfg)
            return "no_start"
        }
    } else {
        hit := PdFindColorCenter(0.356, 0.618, 0.145, 0.068, (rc, gc, bc) => (gc >= 195 && bc <= 95 && rc >= 90 && rc <= 195), 150)
        bx := hit ? hit.x : 0.4275, by := hit ? hit.y : 0.6529
        LogLine(Format("Stockings: clicking Open 1 ({}) at ({:.4f}, {:.4f})...", hit ? "auto" : "fallback", bx, by))
        PdClickFrac(bx, by)
        Nap(500)
    }

    if PdStkIsModalOpen()
        PdStkCloseModal(true)
    if PdStkIsRemoteMachinesOpen()
        PdStkCloseRemoteMachines(stkCfg, true)

    LogLine("Stockings: Frozen Stocking opening started alongside Snow farming.")
    try Webhook.Event("StockingsOpened", "Stockings: Opening started", "Started Frozen Stocking while farming Snow.", 0x3BA55D, false, 60)
    return stkCfg.openAll ? "opened" : "single"
}

; Route in Roblox studs from the 2027 Event spawn to the 2027 Egg pedestal
; Measured with Axe equipped at Speed=55.8: left 800ms (-44.6), back 500ms (+27.9), left 224ms (-12.5)
ReturnToEgg(skipFirstTp := false) {
    static eggRoute := [[-44.6, 0], [0, 27.9], [-12.5, 0]]
    static eggSteps := [[0, 0], [0, -5], [5, 0], [0, 5], [0, 5], [-5, 0], [-5, 0], [0, -5], [0, -5], [0, -5], [5, 0], [5, 0], [5, 0], [0, 5], [0, 5], [0, 5], [0, 5], [-5, 0], [-5, 0], [-5, 0], [-5, 0], [0, -5], [0, -5], [0, -5], [0, -5]]
    Loop 3 {
        if !(skipFirstTp && A_Index = 1)
            TeleportToEggZone()
        Nap(200)
        if !St.axeEquipped
            EquipAxe()
        Note("Walking to the egg")
        St.moveCarry := 0
        for seg in eggRoute {
            Move(seg[1], seg[2], false, "egg_" A_Index)
            Hold([])
            Nap(60)
        }
        Nap(60)
        for step in eggSteps {
            if (step[1] != 0 || step[2] != 0) {
                Move(step[1], step[2], false, "egg_step")
                Hold([])
                Nap(100)
            }
            EnsureElfTutelClosed()
            if (EggVisible(true) && TryToggleEggAutoOpen()) {
                Note("Auto-open is on.", 0)
                return
            }
        }
    }
    throw Error("Could not find the egg.")
}

TryToggleEggAutoOpen() {
    FocusGame()
    LogLine("Pressing T for egg auto-open...")
    Tap("t")
    Nap(350)
    if !MenuOpen()
        return true
    LogLine("T opened Teleport menu — closing it.")
    Tap("t")
    Nap(180)
    return false
}

EnsureEggAutoOpen(&opened := false) {
    opened := false
    if !EggVisible(false)
        return false
    opened := TryToggleEggAutoOpen()
    return opened
}

; Walks from the 2027 Event / Firework portal spawn to the pink "!" Minigame Egg pedestal
GoToMinigameEgg(leaveFirst := false, skipFirstTp := false, &autoStarted := false) {
    autoStarted := false
    route := [[0, Cfg.minigameSouth], [Cfg.minigameEast, 0]]
    if leaveFirst
        LeaveEgg()
    if !skipFirstTp
        TeleportToEggZone()
    Nap(200)
    if !St.axeEquipped
        EquipAxe()
    Webhook.lastHatchSeenAt := 0
    Note("Walking to the Minigame Egg...")
    try Webhook.Event("Minigame", "Walking to Minigame Egg", "Teleported to the 2027 Event and walking to the Minigame Egg.", 0x9B59B6, true, 90)
    St.moveCarry := 0
    for seg in route {
        Move(seg[1], seg[2], false, "minigame_" A_Index)
        Hold([])
        Nap(60)
    }
    St.pos := 0
    Nap(200)
    CaptureFrame("minigame_egg_arrived")
    FlushFrames()
    if (Integer(A_Min) >= 5) {
        if TryToggleEggAutoOpen() {
            autoStarted := true
            Note("Minigame Egg: Auto-open is on.", 0)
        } else {
            Note("Arrived at Minigame Egg (retrying auto-open shortly).", 0)
        }
    } else if EggVisible(false) {
        if TryToggleEggAutoOpen() {
            autoStarted := true
            Note("Minigame Egg: Auto-open is on.", 0)
        }
    } else {
        Note("Arrived at Minigame Egg (waiting for :05).", 0)
    }
}

NudgeOntoMinigameEgg() {
    static offsets := [[-5, 0], [0, -5], [10, 0], [0, 10], [-10, 0]]
    FocusGame()
    for step in offsets {
        Move(step[1], step[2], false, "minigame_nudge")
        Hold([])
        Nap(100)
        if TryToggleEggAutoOpen()
            return true
    }
    return false
}

TestEgg() {
    St.pos := 0
    St.axeEquipped := false
    Cfg.idleMode := NormalizeIdleMode(IniRead(IniPath(), "idle", "Mode", Cfg.idleMode))
    if (Cfg.idleMode = "snow") {
        Note("Snow test started (F7)...")
        ReturnToSnow()
        Cfg.snowStockings := IniRead(IniPath(), "idle", "SnowStockings", Cfg.snowStockings) != "0"
        if Cfg.snowStockings {
            stkCfg := 0
            PdStkEnsureOpening(&stkCfg)
        }
        Note("Snow test complete.", 4000)
        return
    }
    if (Cfg.idleMode = "egg_minigame") {
        Note("Minigame Egg test started (F7)...")
        GoToMinigameEgg(EggVisible())
        Note("Minigame Egg test complete.", 4000)
        return
    }
    Note("Egg test started (F7)...")
    ReturnToEgg()
    Note("Egg test complete.", 4000)
}

; ------------------------------------------------------------------ teleport --

Teleport(skipCamera := false, allowEggLeave := true) {
    Hold([])
    if !St.pos {
        EnsureClassGuiClosed()
        if (allowEggLeave && EggVisible())
            LeaveEgg()
    }
    Loop 5 {
        FocusGame()
        if (A_Index = 1 && St.pos) {
            ; fast path during deliveries: press T immediately instead of pre-checking UI via OCR
            Tap("t")
            Nap(220)
            open := MenuOpen()
        } else {
            if (A_Index = 2) {
                EnsureTreePopupClosed()
                EnsureClassGuiClosed()
                if (allowEggLeave && EggVisible())
                    LeaveEgg()
            }
            open := MenuOpen()
            if !open {
                Tap("t")
                Nap(220)
                open := MenuOpen()
            }
            if (!open && (EnsureTreePopupClosed() || EnsureElfTutelClosed())) {
                Tap("t")
                Nap(220)
                open := MenuOpen()
            }
            if (!open && !allowEggLeave && EggVisible()) {
                ; user had Snow selected but started directly on an egg
                LeaveEgg()
                Tap("t")
                Nap(220)
                open := MenuOpen()
            }
        }
        if open {
            r := GameRect()
            wasUnknown := !St.pos
            tx := (A_Index > 1 && Mod(A_Index, 2) = 0 && r.w / r.h < 1.5) ? 0.5902 : Cfg.tpX
            ty := (A_Index > 1 && Mod(A_Index, 2) = 0 && r.w / r.h < 1.5) ? 0.4708 : Cfg.tpY
            ; Verify/auto-adjust against the actual green Christmas Event Teleport button so shifted layouts never misclick
            if (wasUnknown || A_Index > 1) {
                tpBtn := FindChristmasTeleportButton()
                if tpBtn {
                    inBox := (tx >= tpBtn.leftFrac && tx <= tpBtn.rightFrac && ty >= tpBtn.topFrac && ty <= tpBtn.bottomFrac)
                    if !inBox {
                        if Cfg.trace
                            LogLine(Format("TRACE Teleport adjusted click ({:.4f},{:.4f}) -> auto ({:.4f},{:.4f})", tx, ty, tpBtn.x, tpBtn.y))
                        tx := tpBtn.x, ty := tpBtn.y
                    }
                }
            }
            ClickAt(r.x + r.w * tx, r.y + r.h * ty)
            ; Cross-zone teleports need enough settle time for Roblox's spawn camera reset before SetupCamera rotates
            loadWait := wasUnknown ? Max(Cfg.loadMs, 1750) : Max(Cfg.loadMs, 1000)
            Nap(loadWait)
            stillOpen := MenuOpen()
            if stillOpen {
                Nap(300)
                stillOpen := MenuOpen()
            }
            if !stillOpen {
                if !skipCamera {
                    SetupCamera()
                    St.pos := Net.spawn
                    St.since := 0
                }
                return
            }
            if Cfg.trace
                LogLine(Format("TRACE Teleport click miss try={} ({:.4f},{:.4f})", A_Index, tx, ty))
            CaptureFrame("tp_click_miss_" A_Index)
            Tap("t")    ; click missed: close and retry
        } else {
            if Cfg.trace
                LogLine("TRACE Teleport menu not detected try=" A_Index)
            CaptureFrame("tp_blocked_" A_Index)
            if (allowEggLeave && EggVisible())
                LeaveEgg()
            else if (allowEggLeave && !St.pos && A_Index >= 2) {
                ; step away from the egg even if hatch animations hide the prompt
                Hold(A_Index >= 3 ? ["a", Cfg.leaveKey] : [Cfg.leaveKey])
                Nap(900)
                Hold([])
                Nap(200)
            }
        }
        Nap(150)
    }
    FlushFrames()
    throw Error("Teleport failed. Hover the Christmas Event Teleport button and press " FormatKeyLabel(Cfg.keySaveTp) ".")
}

LeaveEgg() {
    Note("Leaving the egg")
    Hold([Cfg.leaveKey])
    Nap(Cfg.leaveMs)
    Hold([])
    Nap(150)
}

SetupCamera() {
    r := GameRect()
    MouseMove r.x + r.w * 0.5, r.y + r.h * 0.5, 0
    Nap(20)
    if !St.zoomed {
        Loop 30 {
            Send "{WheelUp}"
            Nap(8)
        }
        Nap(70)
        Loop Cfg.zoomNotches {
            Send "{WheelDown}"
            Nap(25)
        }
        St.zoomed := true
    }
    ; spawn faces west: turn right about 90 degrees so that W = north on the map
    SendEvent "{" Cfg.turnKey " down}"
    try Nap(Cfg.turnMs)
    finally SendEvent "{" Cfg.turnKey " up}"
    St.camAngle := 0
    Nap(40)
    CaptureFrame("after_camera")
}

; ------------------------------------------------------------------ movement --

; "w:7400,a:2600" -> timings measured from the video, scaled to your speed
CopiedWalk(spec) {
    for part in StrSplit(spec, ",", " ") {
        kv := StrSplit(part, ":")
        Hold(StrSplit(kv[1]))
        Nap(Number(kv[2]) * 38 / Cfg.speed)
        Hold([])
        Nap(60)
    }
}

WalkStationFromSpawn() {
    WalkNodes(["spawn", "south", "preTree", "plazaMid", "gapN", "ia1", "n1", "n2", "oa1", "station"])
}

WalkNodes(names) {
    raw := []
    for name in names
        raw.Push(Net.ids[name])
    WalkPath(raw)
}

WalkRoute(from, to) {
    WalkPath(PathTo(from, to))
}

WalkPath(raw) {
    if (raw.Length < 2)
        return
    pts := [Net.pts[raw[1]]]
    labels := [NodeLabel(raw[1])]
    Loop raw.Length - 1 {
        idx := raw[A_Index + 1]
        nxt := Net.pts[idx]
        lbl := NodeLabel(idx)
        if (pts.Length >= 2) {
            a := pts[pts.Length - 1], b := pts[pts.Length]
            v1x := b[1] - a[1], v1y := b[2] - a[2]
            v2x := nxt[1] - b[1], v2y := nxt[2] - b[2]
            l1 := Sqrt(v1x * v1x + v1y * v1y)
            l2 := Sqrt(v2x * v2x + v2y * v2y)
            ; merge consecutive segments only when truly collinear (< ~1.1 deg) so curves are not clipped
            if (l1 > 0 && l2 > 0 && (l1 + l2) < 160 && (v1x * v2x + v1y * v2y) > 0.9998 * l1 * l2) {
                pts[pts.Length] := nxt
                labels[labels.Length] := lbl
                continue
            }
        }
        pts.Push(nxt)
        labels.Push(lbl)
    }
    WalkSegments(pts, labels)
}

WalkSegments(pts, labels) {
    if (pts.Length < 2)
        return
    if Cfg.trace {
        pathStr := ""
        for lbl in labels
            pathStr .= (pathStr = "" ? "" : " -> ") lbl
        LogLine("TRACE WalkRoute " pathStr)
        CaptureFrame("start_" labels[1])
    }
    St.moveCarry := 0
    Loop pts.Length - 1 {
        Move(pts[A_Index + 1][1] - pts[A_Index][1], pts[A_Index + 1][2] - pts[A_Index][2], false, labels[A_Index + 1])
        if (Cfg.trace && A_Index < pts.Length - 1) {
            tCap := NowMs()
            CaptureFrame("wp_" labels[A_Index + 1])
            St.moveCarry += NowMs() - tCap
        }
    }
    St.moveCarry := 0
    Hold([])
    if Cfg.trace
        CaptureFrame("wp_" labels[pts.Length])
    FlushFrames()
}

; Walks a map vector cleanly without bowing off curved roads into the snow
Move(dx, dy, tapE := false, label := "") {
    ax := Abs(dx), ay := Abs(dy)
    diag := Min(ax, ay) * 1.41421356 / Cfg.speed * 1000
    straight := (Max(ax, ay) - Min(ax, ay)) / Cfg.speed * 1000
    total := diag + straight
    if (total < 12)
        return
    kx := dx > 0 ? "d" : "a"
    ky := dy > 0 ? "s" : "w"
    ks := ax >= ay ? kx : ky
    n := Max(1, Round(total / 220))
    dStep := diag / n
    sStep := straight / n
    if Cfg.trace
        LogLine(Format("TRACE Move dx={:.1f} dy={:.1f} total={:.0f}ms n={} straight={:.0f}ms diag={:.0f}ms ks={} kx={} ky={}", dx, dy, total, n, sStep, dStep, ks, kx, ky))
    sAcc := 0, dAcc := 0, carry := St.moveCarry, St.moveCarry := 0
    Loop n {
        sAcc += sStep, dAcc += dStep
        sDo := (sAcc >= 18 || (A_Index = n && sAcc >= 10)) ? sAcc : 0
        dDo := (dAcc >= 18 || (A_Index = n && dAcc >= 10)) ? dAcc : 0
        if (sDo > 0)
            sAcc := 0
        if (dDo > 0)
            dAcc := 0
        phases := ax >= ay ? [[[ks], sDo], [[kx, ky], dDo]] : [[[kx, ky], dDo], [[ks], sDo]]
        for ph in phases {
            if (ph[2] <= 0)
                continue
            wait := Max(0, ph[2] - carry), carry := Max(0, carry - ph[2])
            Hold(ph[1]), NapTap(wait, tapE)
        }
        if (Cfg.trace && Mod(A_Index, 2) = 0 && A_Index < n) {
            tCap := NowMs()
            CaptureFrame("mid_" (label != "" ? label : "seg") "_" A_Index)
            carry += NowMs() - tCap
        }
    }
}

NapTap(ms, tapE) {
    if !tapE {
        Nap(ms)
        return
    }
    tEnd := ActiveMs() + ms
    while (ActiveMs() < tEnd) {
        if St.paused
            CheckPaused()
        SendEvent "{e down}"
        Nap(Min(40, Max(0, tEnd - ActiveMs())))
        SendEvent "{e up}"
        Nap(Min(40, Max(0, tEnd - ActiveMs())))
    }
}

Hold(keys) {
    want := Map()
    for k in keys
        if (k != "")
            want[k] := true
    drop := []
    for k in St.held
        if !want.Has(k)
            drop.Push(k)
    for k in drop {
        SendEvent "{" k " up}"
        St.held.Delete(k)
    }
    for k in want
        if !St.held.Has(k) {
            SendEvent "{" k " down}"
            St.held[k] := true
        }
}

ReleaseAll() {
    for k in ["w", "a", "s", "d", "e", "Left", "Right"]
        SendEvent "{" k " up}"
    St.held := Map()
}

Tap(key) {
    SendEvent "{" key " down}"
    Nap(35)
    SendEvent "{" key " up}"
}

ClickAt(x, y) {
    tx := Round(x), ty := Round(y)
    MouseMove tx, ty, 0
    Nap(20)
    MouseMove 2, 2, 0, "R"     ; trigger Roblox UI hover detection
    Nap(15)
    MouseMove -2, -2, 0, "R"
    Nap(30)
    Click "Down"
    Nap(50)                    ; hold long enough for Roblox to register the frame
    Click "Up"
}

ActiveMs() => NowMs() - St.pausedMs

CheckPaused() {
    if !St.paused
        return 0
    saved := []
    for k in St.held
        saved.Push(k)
    turnKey := St.turnKeyHeld
    tPause := NowMs()
    ReleaseAll()
    wasBusy := IniRead(ScriptRunner.ActivityPath, "busy", "present_delivery", "0") = "1"
    if wasBusy
        ScriptRunner.SetScriptBusy("present_delivery", false, 0)
    ToolTip "PAUSED - " FormatKeyLabel(Cfg.keyPause) " to resume, " FormatKeyLabel(Cfg.keyStop) " to stop", 10, 10
    while (St.paused && !St.stop)
        Sleep 50
    if St.stop
        throw StopRun("stop")
    if wasBusy {
        ScriptRunner.WaitForGuard(30000, () => St.stop)
        ScriptRunner.SetScriptBusy("present_delivery", true, 0)
    }
    FocusGame()
    if (turnKey != "")
        SendEvent "{" turnKey " down}"
    if saved.Length
        Hold(saved)
    dur := NowMs() - tPause
    St.pausedMs += dur
    return dur
}

Nap(ms) {
    tEnd := ActiveMs() + ms
    Loop {
        if St.stop
            throw StopRun("stop")
        if St.paused
            CheckPaused()
        if (!St.paused && !St.stop && (NowMs() - St.lastDiscCheck >= 1000))
            CheckSessionGuardSignal()
        left := tEnd - ActiveMs()
        if (left <= 0)
            return
        if (left > 25)
            Sleep 10
        else
            DllCall("Sleep", "UInt", 1)
    }
}

NowMs() {
    static freq := 0
    if !freq
        DllCall("QueryPerformanceFrequency", "Int64*", &freq)
    DllCall("QueryPerformanceCounter", "Int64*", &t := 0)
    return t * 1000 / freq
}

; ------------------------------------------------------------ screen reading --

PdIsRobloxExe(procName) {
    p := StrLower(Trim(String(procName)))
    return (RegExMatch(p, "^robloxplayer[a-z0-9_-]*\.exe$") > 0) && !RegExMatch(p, "(?:launcher|installer|crash)")
}

PdFindGameHwnd() {
    s := Trim(String(Cfg.window))
    if (s != "" && s != "ahk_exe RobloxPlayerBeta.exe") {
        try {
            if (hwnd := WinExist(s))
                return hwnd
        }
    }
    try {
        activeHwnd := WinActive("A")
        if (activeHwnd && PdIsRobloxExe(WinGetProcessName("ahk_id " activeHwnd)))
            return activeHwnd
    }
    try {
        if (hwnd := WinExist("ahk_exe RobloxPlayerBeta.exe"))
            return hwnd
    }
    for criteria in ["ahk_class WINDOWSCLIENT", "ahk_exe RobloxPlayerBetaVR.exe", "ahk_exe RobloxPlayerVR.exe"] {
        try {
            for hwnd in WinGetList(criteria) {
                try if PdIsRobloxExe(WinGetProcessName("ahk_id " hwnd))
                    return hwnd
            }
        }
    }
    return 0
}

PdIsGameActive() {
    activeHwnd := 0
    try activeHwnd := WinActive("A")
    if !activeHwnd
        return false
    s := Trim(String(Cfg.window))
    if (s != "" && s != "ahk_exe RobloxPlayerBeta.exe") {
        try return WinActive(s) = activeHwnd
    }
    try return PdIsRobloxExe(WinGetProcessName("ahk_id " activeHwnd))
    return false
}

GameRect() {
    hwnd := PdFindGameHwnd()
    if !hwnd
        throw Error("Roblox window not found.")
    if !PdIsGameActive()
        throw Error("Roblox lost focus, so I stopped.")
    WinGetClientPos &x, &y, &w, &h, "ahk_id " hwnd
    return {x: x, y: y, w: w, h: h}
}

ForceWindowSize(targetW := 1024, targetH := 768) {
    hwnd := PdFindGameHwnd()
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
    if Cfg.trace {
        WinGetClientPos &cx2, &cy2, &cw2, &ch2, hwnd
        if (cw2 != targetW || ch2 != targetH)
            LogLine(Format("TRACE ForceWindowSize got {}x{} (wanted {}x{})", cw2, ch2, targetW, targetH))
    }
}

FocusGame() {
    hwnd := PdFindGameHwnd()
    if !hwnd
        throw Error("Roblox window not found.")
    if PdIsGameActive() {
        WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hwnd
        if (cw = Cfg.windowW && ch = Cfg.windowH)
            return
    }
    WinActivate "ahk_id " hwnd
    if !WinWaitActive("ahk_id " hwnd, , 3)
        throw Error("Could not focus Roblox.")
    Sleep 100
    ForceWindowSize(Cfg.windowW, Cfg.windowH)
    Sleep 50
}

; Brings Roblox back to the front if something else took focus, and reports it.
EnsureRobloxFocus() {
    if (!PdFindGameHwnd() || PdIsGameActive())
        return
    other := ""
    try other := WinGetProcessName("A")
    if (other = "")
        other := "unknown"
    LogLine("Roblox lost focus (active window: " other ") - bringing it back.")
    try {
        FocusGame()
    } catch Error as err {
        Webhook.Event("Focus", "Roblox lost focus - could not recover", "Focus was on " other ". " err.Message, 0xED4245, false, 60, true)
        throw err
    }
    Webhook.Event("Focus", "Roblox lost focus - recovered", "Focus was on " other ". Roblox was brought back to the front at the start of the run.", 0xFAA61A, true, 60)
}

WarnNoAxe(reason) {
    SoundBeep 700, 250
    SoundBeep 500, 350
    Note("WARNING: Axe may not be equipped! (" reason ") Equip your axe or press " FormatKeyLabel(Cfg.keyCalibrate) " to calibrate.", 7000)
    Webhook.Event("Axe", "Axe may not be equipped", reason, 0xFAA61A, true, 120)
}

; OCR a part of the game window, given as fractions of its size
ReadArea(fx, fy, fw, fh, scale) {
    if St.stop
        throw StopRun("stop")
    r := GameRect()
    w := Round(r.w * fw), h := Round(r.h * fh)
    scale := Min(scale, (OCR.MaxImageDimension - 10) / Max(w, h))
    return OCR.FromRect(Round(r.x + r.w * fx), Round(r.y + r.h * fy), w, h, {scale: scale})
}

; OCR a region upscaled with GDI+ (optional contrast: 1=soft, 2=crisp dark ink; >=10 binary thresh; >=1000 soft clamp; splitGap inserts gap at splitFx)
ReadAreaSmooth(fx, fy, fw, fh, scale, contrast := 0, stretchX := 1.0, interp := 7, pad := -1, splitGap := 0, splitFx := 0.9325) {
    if St.stop
        throw StopRun("stop")
    r := GameRect()
    rx0 := Round(r.x + r.w * fx), ry0 := Round(r.y + r.h * fy)
    w := Round(r.w * fw), h := Round(r.h * fh)
    scale := Min(scale, (OCR.MaxImageDimension - 64) / Max((w + splitGap) * stretchX, h))
    if ((scale <= 1.05 && splitGap <= 0 && contrast < 10) || !EnsureGdip())
        return OCR.FromRect(rx0, ry0, w, h, {scale: scale})
    hbm := OCR.CreateHBitmap(rx0, ry0, w, h, 0, 1)
    if (pad < 0)
        pad := (contrast > 0 || stretchX > 1.01 || splitGap > 0) ? 24 : 0
    pSrc := 0, pWork := 0, pDst := 0, pGfx := 0, pWGfx := 0, pAttr := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pSrc) || !pSrc)
        return OCR.FromRect(rx0, ry0, w, h, {scale: scale})
    try {
        wWork := w + (splitGap > 0 ? splitGap : 0)
        splitX := (splitGap > 0) ? Max(1, Min(w - 1, Round(r.x + r.w * splitFx) - rx0)) : 0
        if (splitX > 0) {
            if (DllCall("gdiplus\GdipCreateBitmapFromScan0", "int", wWork, "int", h, "int", 0, "int", 0x26200A, "ptr", 0, "ptr*", &pWork) || !pWork)
                return OCR.FromRect(rx0, ry0, w, h, {scale: scale})
            if (DllCall("gdiplus\GdipGetImageGraphicsContext", "ptr", pWork, "ptr*", &pWGfx) || !pWGfx)
                return OCR.FromRect(rx0, ry0, w, h, {scale: scale})
            DllCall("gdiplus\GdipSetInterpolationMode", "ptr", pWGfx, "int", 5)
            DllCall("gdiplus\GdipGraphicsClear", "ptr", pWGfx, "uint", 0xFFFFFFFF)
            DllCall("gdiplus\GdipDrawImageRectRectI", "ptr", pWGfx, "ptr", pSrc, "int", 0, "int", 0, "int", splitX, "int", h, "int", 0, "int", 0, "int", splitX, "int", h, "int", 2, "ptr", 0, "ptr", 0, "ptr", 0)
            DllCall("gdiplus\GdipDrawImageRectRectI", "ptr", pWGfx, "ptr", pSrc, "int", splitX + splitGap, "int", 0, "int", w - splitX, "int", h, "int", splitX, "int", 0, "int", w - splitX, "int", h, "int", 2, "ptr", 0, "ptr", 0, "ptr", 0)
            DllCall("gdiplus\GdipDeleteGraphics", "ptr", pWGfx), pWGfx := 0
            pUse := pWork
        } else {
            wWork := w
            pUse := pSrc
        }
        sW := Ceil(wWork * scale * stretchX), sH := Ceil(h * scale)
        if (DllCall("gdiplus\GdipCreateBitmapFromScan0", "int", sW + pad * 2, "int", sH + pad * 2, "int", 0, "int", 0x26200A, "ptr", 0, "ptr*", &pDst) || !pDst)
            return OCR.FromRect(rx0, ry0, w, h, {scale: scale})
        if (DllCall("gdiplus\GdipGetImageGraphicsContext", "ptr", pDst, "ptr*", &pGfx) || !pGfx)
            return OCR.FromRect(rx0, ry0, w, h, {scale: scale})
        DllCall("gdiplus\GdipSetInterpolationMode", "ptr", pGfx, "int", interp)
        if (pad > 0)
            DllCall("gdiplus\GdipGraphicsClear", "ptr", pGfx, "uint", 0xFFFFFFFF)
        if (contrast >= 1000) {
            th := contrast - 1000
            loop h {
                py := A_Index - 1
                loop wWork {
                    px := A_Index - 1
                    argb := 0
                    DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pUse, "int", px, "int", py, "uint*", &argb)
                    lum := 0.299 * ((argb >> 16) & 0xFF) + 0.587 * ((argb >> 8) & 0xFF) + 0.114 * (argb & 0xFF)
                    if (lum >= th)
                        col := 0xFFFFFFFF
                    else {
                        g := Min(255, Max(0, Round((lum - 40) * 255.0 / (th - 40))))
                        col := 0xFF000000 | (g << 16) | (g << 8) | g
                    }
                    DllCall("gdiplus\GdipBitmapSetPixel", "ptr", pUse, "int", px, "int", py, "uint", col)
                }
            }
        } else if (contrast >= 10) {
            loop h {
                py := A_Index - 1
                loop wWork {
                    px := A_Index - 1
                    argb := 0
                    DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pUse, "int", px, "int", py, "uint*", &argb)
                    lum := 0.299 * ((argb >> 16) & 0xFF) + 0.587 * ((argb >> 8) & 0xFF) + 0.114 * (argb & 0xFF)
                    DllCall("gdiplus\GdipBitmapSetPixel", "ptr", pUse, "int", px, "int", py, "uint", (lum < contrast) ? 0xFF000000 : 0xFFFFFFFF)
                }
            }
        } else if (contrast > 0 && !DllCall("gdiplus\GdipCreateImageAttributes", "ptr*", &pAttr) && pAttr) {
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
        DllCall("gdiplus\GdipDrawImageRectRectI", "ptr", pGfx, "ptr", pUse, "int", pad, "int", pad, "int", sW, "int", sH, "int", 0, "int", 0, "int", wWork, "int", h, "int", 2, "ptr", pAttr, "ptr", 0, "ptr", 0)
        DllCall("gdiplus\GdipDeleteGraphics", "ptr", pGfx), pGfx := 0
        return OCR.FromBitmap(pDst, {scale: 1})
    } finally {
        if pAttr
            DllCall("gdiplus\GdipDisposeImageAttributes", "ptr", pAttr)
        if pWGfx
            DllCall("gdiplus\GdipDeleteGraphics", "ptr", pWGfx)
        if pGfx
            DllCall("gdiplus\GdipDeleteGraphics", "ptr", pGfx)
        if pDst
            DllCall("gdiplus\GdipDisposeImage", "ptr", pDst)
        if pWork
            DllCall("gdiplus\GdipDisposeImage", "ptr", pWork)
        if pSrc
            DllCall("gdiplus\GdipDisposeImage", "ptr", pSrc)
    }
}

OcrDigits(s) {
    s := StrReplace(s, "I", "1", true)
    s := StrReplace(s, "l", "1", true)
    s := StrReplace(s, "i", "1", true)
    s := StrReplace(s, "O", "0", true)
    s := StrReplace(s, "o", "0", true)
    s := StrReplace(s, "S", "5", true)
    s := StrReplace(s, "s", "5", true)
    s := StrReplace(s, "Z", "2", true)
    s := StrReplace(s, "z", "2", true)
    return StrReplace(s, "B", "8", true)
}

ParseListResult(result, allowBare := false) {
    list := Map()
    hasHash := Map()
    inList := false
    rawHouses := 0
    for line in result.Lines {
        if RegExMatch(line.Text, "i)(?:Delivery(\s*List)?|D[eo]l[il]v\w*\s*L[il]st)") {
            inList := true
            continue
        }
        if (inList && RegExMatch(line.Text, "i)\b(?:Rewards?|Advent|Part\s*2|Gifts?\s*Left)\b"))
            break
        if (allowBare && RegExMatch(line.Text, "i)l[i1]st|deliv|rewards?|advent|part|left"))
            continue
        isHouseLine := RegExMatch(line.Text, "i)(?:H[o0e][uv][saetcz3n][eo]|Heu[ta]e|Hsu[ea]e|H[o0e][uv][a-z\.]{1,2}(?=\s*#))") > 0
        if (!inList && !isHouseLine && !allowBare)
            continue
        if (isHouseLine || RegExMatch(line.Text, "^\s*[-\*\x{2022}\x{2014}]"))
            rawHouses += 1
        rowText := RegExReplace(line.Text, "i)(#\s*[1-3])\s+([0-9])(?=\s*[x\x{00D7}*(])", "$1$2")
        count := 1
        if RegExMatch(rowText, "i)(?:\(\s*[x\x{00D7}*t]?|(?<=[0-9IlOSBiszZqQ])[rft7x\x{00D7}*]{1,2}|(?<!#)\s+[Ilitfr71|(\x{2018}\x{201C}]?[x\x{00D7}*])\s*([0-9IlOSBiszZ]+)\)?", &c) {
            cd := OcrDigits(c[1])
            if IsInteger(cd)
                count := Integer(cd)
        }
        clean := RegExReplace(rowText, "i)\(.*$|(?<!#)(?:^|\s)[Ilitf1|(\x{2018}\x{201C}]?[x\x{00D7}*]\s*[0-9IlOSBiszZ]+\)?.*$|(?<=[0-9IlOSBiszZqQ])[rftx\x{00D7}*][x\x{00D7}*]?[0-9IlOSBiszZ]+.*$|(?<=[0-9IlOSBiszZqQ])7[0-9IlOSBiszZ]+.*$|(?<=[0-9]{2})[A-Za-z]+\)\s*$|(?:^\s*[x\x{00D7}*]?\s*[0-9IlOSBiszZ]+|\s+[0-9IlOSBiszZ]+)\)\s*$", "")
        clean := RegExReplace(clean, "(#\s*[0-9IlOSBiszZqQ])['\x{2018}\x{2019}\x{60}]([0-9IlOSBiszZqQ])", "$1$2")
        requireDigit := true
        matchedHash := false
        if RegExMatch(clean, "#\s*([0-9IlOSBiszZqQ]{1,3})(?=\s|$|\))", &m) {
            digits := StrReplace(StrReplace(OcrDigits(m[1]), "q", "4", true), "Q", "4", true)
            requireDigit := false
            matchedHash := true
            if !RegExMatch(m[1], "[0-9qQ]")
                continue
            if (StrLen(digits) = 3 && Integer(digits) > 38 && RegExMatch(SubStr(digits, 1, 1), "[04789]"))
                digits := SubStr(digits, 2)
            else if (StrLen(digits) = 3 && RegExMatch(digits, "^[1-3]14$"))
                digits := SubStr(digits, 1, 1) "4"
        } else if (isHouseLine && RegExMatch(clean, "(?:\s|[*+#])([0-9IlOSBiszZ]{1,2})\s*$", &m)) {
            digits := OcrDigits(m[1])
        } else if (isHouseLine && RegExMatch(clean, "\s([0-9IlOSBiszZ]{0,2}[0-9][0-9IlOSBiszZ]{0,2})\s*$", &m)) {
            digits := OcrDigits(m[1])
            if (StrLen(digits) = 3 && RegExMatch(SubStr(digits, 1, 1), "[0489]"))
                digits := SubStr(digits, 2)
            else if (StrLen(digits) = 3 && RegExMatch(digits, "^[1-3]14$"))
                digits := SubStr(digits, 1, 1) "4"
        } else if (allowBare && RegExMatch(clean, "^\s*[\#$*+E\-\x{2022}\x{2014}]?\s*([0-9IlOSBiszZ]{1,2})\s*$", &m)) {
            digits := OcrDigits(m[1])
        } else
            continue
        if (!IsInteger(digits) || (requireDigit && !RegExMatch(m[1], "[0-9]")))
            continue
        house := Integer(digits)
        if !Data.houses.Has(house)
            continue
        list[house] := count
        if matchedHash
            hasHash[house] := true
    }
    return {list: list, hasHash: hasHash, rawHouses: rawHouses, sawHeader: inList, rawText: result.Text}
}

ListScanSpecs() => [
    [0.874, 0.175, 0.114, 0.265, 0.694, 0, 1.35, 7],
    [0.874, 0.175, 0.114, 0.265, 1.389, 0, 1.00, 7],
    [0.874, 0.245, 0.114, 0.195, 0.694, 0, 1.35, 7],
    [0.874, 0.175, 0.114, 0.265, 0.833, 120, 1.00, 7],
    [0.874, 0.175, 0.114, 0.265, 1.111, 1150, 1.00, 7]
]

SampleInk(grid, h, w, fy, fx) {
    if (fx < 0 || fx > w - 1 || fy < 0 || fy > h - 1)
        return 0.0
    x0 := Floor(fx), y0 := Floor(fy)
    x1 := Min(w - 1, x0 + 1), y1 := Min(h - 1, y0 + 1)
    dx := fx - x0, dy := fy - y0
    r0 := grid[y0 + 1][x0 + 1] * (1 - dx) + grid[y0 + 1][x1 + 1] * dx
    r1 := grid[y1 + 1][x0 + 1] * (1 - dx) + grid[y1 + 1][x1 + 1] * dx
    return r0 * (1 - dy) + r1 * dy
}

; Measures the number after '#' directly from row pixels.
; count: 1 or 2 digits (0 = unsure). tens: the first of two digits (1-3) when its shape is clear, else 0.
NumberShape(pBox, y0, y1, bw) {
    static tmpl1 := [
        [0.36, 0.93], [0.99, 1.00], [0.97, 1.00], [0.36, 1.00],
        [0.33, 1.00], [0.33, 1.00], [0.26, 0.95]
    ]
    static tmpl2 := [
        [0.38, 0.91, 0.86, 0.23], [0.98, 0.83, 0.89, 0.88], [1.00, 0.17, 0.40, 1.00],
        [0.33, 0.14, 0.86, 0.93], [0.30, 0.94, 0.99, 0.47], [0.98, 1.00, 0.81, 0.63],
        [0.96, 1.00, 1.00, 0.99]
    ]
    static tmpl3 := [
        [0.57, 0.95, 0.86, 0.25], [1.00, 0.78, 0.89, 0.88], [0.26, 0.46, 0.86, 0.85],
        [0.00, 0.74, 1.00, 0.69], [0.67, 0.01, 0.49, 0.96], [1.00, 0.77, 0.89, 0.83],
        [0.55, 0.94, 0.86, 0.24]
    ]
    info := {count: 0, tens: 0, width: 0.0}
    bh := y1 - y0 + 1
    if (bh < 5 || bw < 40)
        return info
    ; 256-bin luminance histogram to normalize ink [0=cream bg, 1=dark ink]
    hist := []
    Loop 256
        hist.Push(0)
    raw := []
    Loop bh {
        py := A_Index - 1
        row := []
        Loop bw {
            px := A_Index - 1
            argb := 0
            DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBox, "int", px, "int", y0 + py, "uint*", &argb)
            l := 0.299 * ((argb >> 16) & 0xFF) + 0.587 * ((argb >> 8) & 0xFF) + 0.114 * (argb & 0xFF)
            row.Push(l)
            b := Max(1, Min(256, Round(l) + 1))
            hist[b] += 1
        }
        raw.Push(row)
    }
    total := bw * bh
    tInk := Floor(total * 0.02), tBg := Floor(total * 0.90)
    acc := 0, ink := 0, bg := 255, gotInk := false, gotBg := false
    Loop 256 {
        acc += hist[A_Index]
        if (!gotInk && acc >= tInk)
            ink := A_Index - 1, gotInk := true
        if (!gotBg && acc >= tBg)
            bg := A_Index - 1, gotBg := true
    }
    span := Max(40.0, bg - ink)
    grid := []
    Loop bh {
        ry := raw[A_Index]
        row := []
        Loop bw {
            v := (bg - ry[A_Index]) / span
            row.Push(v < 0 ? 0.0 : (v > 1 ? 1.0 : v))
        }
        grid.Push(row)
    }
    ; Find word runs using rows 1..bh-1 so 1px descenders from "(x2)" above cannot bridge gaps
    rawRuns := []
    inR := false, rs := 0
    Loop bw {
        px := A_Index - 1
        hasInk := false
        py := 2
        while (py <= bh) {
            if (grid[py][px + 1] > 0.35) {
                hasInk := true
                break
            }
            py += 1
        }
        if (hasInk && !inR)
            inR := true, rs := px
        else if (!hasInk && inR) {
            inR := false
            rawRuns.Push([rs, px - 1])
        }
    }
    if inR
        rawRuns.Push([rs, bw - 1])
    ; Merge 1px internal gaps (keeps "House" and "#3 4" together; splits words on >=2 empty cols)
    runs := []
    for r in rawRuns {
        if (runs.Length > 0 && (r[1] - runs[runs.Length][2] - 1) <= 1)
            runs[runs.Length][2] := r[2]
        else
            runs.Push([r[1], r[2]])
    }
    idx := 1
    if (runs.Length > 0 && runs[1][1] <= 4 && (runs[1][2] - runs[1][1]) <= 6) {
        bx := runs[1][1], maxCol := 0.0
        while (bx <= runs[1][2]) {
            cSum := 0.0
            Loop bh
                cSum += grid[A_Index][bx + 1]
            if (cSum / bh > maxCol)
                maxCol := cSum / bh
            bx += 1
        }
        if (maxCol > 0.70)
            idx := 2
    }
    ; Skip optional left border and optional bullet dash '-' (may drop below threshold) before "House"
    while (runs.Length >= idx + 2 && (runs[idx][2] - runs[idx][1]) <= Max(5, Round(bh * 0.8)))
        idx += 1
    if (runs.Length < idx + 1)
        return info
    gx0 := runs[idx + 1][1], gx1 := runs[idx + 1][2]
    if (gx1 - gx0 < 6)
        return info
    u := (bh - 1) / 6.0
    ; Locate the '#' -> digit valley right after '#'s right bar
    vFrom := Max(gx0 + 3, Round(gx0 + 4.5 * u))
    vTo := Min(bw - 1, Round(gx0 + 7.2 * u))
    if (vTo < vFrom)
        return info
    minCol := 9.0, valleyX := vFrom
    vx := vFrom
    while (vx <= vTo) {
        cSum := 0.0
        Loop bh
            cSum += grid[A_Index][vx + 1]
        cm := cSum / bh
        if (cm < minCol)
            minCol := cm, valleyX := vx
        vx += 1
    }
    if (minCol > 0.30)
        return info
    dStart := valleyX + 1
    ; Verify '#' peak exists immediately left of the valley
    peakL := 0.0
    lx := Max(gx0, valleyX - 3)
    while (lx < valleyX) {
        cSum := 0.0
        Loop bh
            cSum += grid[A_Index][lx + 1]
        cm := cSum / bh
        if (cm > peakL)
            peakL := cm
        lx += 1
    }
    if (peakL < 0.58)
        return info
    info.width := (gx1 - dStart) / u
    if (info.width >= 1.0 && info.width <= 4.2)
        info.count := 1
    else if (info.width >= 4.8 && info.width <= 10.0)
        info.count := 2
    if (info.count != 2)
        return info
    mse1 := 9.0, mse2 := 9.0, mse3 := 9.0
    for shift in [0.0, 0.5] {
        xBase := dStart + shift
        e1 := 0.0
        Loop 7 {
            r := A_Index
            Loop 2 {
                dv := SampleInk(grid, bh, bw, (r - 1) * u, xBase + (A_Index - 1) * u) - tmpl1[r][A_Index]
                e1 += dv * dv
            }
        }
        e1 /= 14.0
        if (e1 < mse1)
            mse1 := e1
        e2 := 0.0, e3 := 0.0
        Loop 7 {
            r := A_Index
            Loop 4 {
                sv := SampleInk(grid, bh, bw, (r - 1) * u, xBase + (A_Index - 1) * u)
                d2 := sv - tmpl2[r][A_Index], e2 += d2 * d2
                d3 := sv - tmpl3[r][A_Index], e3 += d3 * d3
            }
        }
        e2 /= 28.0, e3 /= 28.0
        if (e2 < mse2)
            mse2 := e2
        if (e3 < mse3)
            mse3 := e3
    }
    ; only trust the tens digit when one shape clearly beats the other two
    if (mse1 <= 0.08 && Min(mse2, mse3) - mse1 >= 0.05)
        info.tens := 1
    else if (mse2 <= 0.08 && Min(mse1, mse3) - mse2 >= 0.05)
        info.tens := 2
    else if (mse3 <= 0.08 && Min(mse1, mse2) - mse3 >= 0.05)
        info.tens := 3
    return info
}

; Raw OCR values that the pixel check overruled during the last row read.
ShapeRejects() {
    static rejected := Map()
    return rejected
}

ShapeAllows(shape, house) {
    if (shape.count = 2 && house < 10)
        return false
    if (shape.count = 1 && house = 10)
        return false
    if (shape.tens && house >= 10 && house // 10 != shape.tens)
        return false
    return true
}

; Fixes known OCR confusions: 3x read as 1x, 14 read as 1, 8 read as 10.
; Returns the corrected house, or 0 when the read is impossible and cannot be repaired.
FixHouseByShape(house, pBox, y0, y1, bw) {
    shape := NumberShape(pBox, y0, y1, bw)
    fixed := house
    if (shape.tens && fixed >= 10)
        fixed := shape.tens * 10 + Mod(fixed, 10)
    else if (shape.count = 2 && fixed < 10) {
        h4 := MatchHouseEndsIn4(pBox, y0, y1, bw)
        fixed := (h4 >= 10) ? h4 : 0
    } else if (shape.count = 1 && fixed = 10)
        fixed := MatchTrailing8As3(pBox, y0, y1, bw) ? 8 : 0
    if (fixed > 0 && !Data.houses.Has(fixed))
        fixed := 0
    if (fixed != house) {
        ShapeRejects()[house] := true
        LogLine("Pixel check: OCR read #" house " (width " Round(shape.width, 1) ") -> " (fixed ? "#" fixed : "rejected"))
    }
    return fixed
}

; Detects a Delivery List row ending in '4' (#4/#14/#24/#34) directly from row pixels.
; Returns 4, 14, 24, 34, or 0 if not a confident trailing-4 match.
MatchHouseEndsIn4(pBox, y0, y1, bw) {
    static tmpl1 := [
        [0.36, 0.93], [0.99, 1.00], [0.97, 1.00], [0.36, 1.00],
        [0.33, 1.00], [0.33, 1.00], [0.26, 0.95]
    ]
    static tmpl2 := [
        [0.38, 0.91, 0.86, 0.23], [0.98, 0.83, 0.89, 0.88], [1.00, 0.17, 0.40, 1.00],
        [0.33, 0.14, 0.86, 0.93], [0.30, 0.94, 0.99, 0.47], [0.98, 1.00, 0.81, 0.63],
        [0.96, 1.00, 1.00, 0.99]
    ]
    static tmpl3 := [
        [0.57, 0.95, 0.86, 0.25], [1.00, 0.78, 0.89, 0.88], [0.26, 0.46, 0.86, 0.85],
        [0.00, 0.74, 1.00, 0.69], [0.67, 0.01, 0.49, 0.96], [1.00, 0.77, 0.89, 0.83],
        [0.55, 0.94, 0.86, 0.24]
    ]
    bh := y1 - y0 + 1
    if (bh < 5 || bw < 40)
        return 0
    ; 256-bin luminance histogram to normalize ink [0=cream bg, 1=dark ink]
    hist := []
    Loop 256
        hist.Push(0)
    raw := []
    Loop bh {
        py := A_Index - 1
        row := []
        Loop bw {
            px := A_Index - 1
            argb := 0
            DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBox, "int", px, "int", y0 + py, "uint*", &argb)
            l := 0.299 * ((argb >> 16) & 0xFF) + 0.587 * ((argb >> 8) & 0xFF) + 0.114 * (argb & 0xFF)
            row.Push(l)
            b := Max(1, Min(256, Round(l) + 1))
            hist[b] += 1
        }
        raw.Push(row)
    }
    total := bw * bh
    tInk := Floor(total * 0.02), tBg := Floor(total * 0.90)
    acc := 0, ink := 0, bg := 255, gotInk := false, gotBg := false
    Loop 256 {
        acc += hist[A_Index]
        if (!gotInk && acc >= tInk)
            ink := A_Index - 1, gotInk := true
        if (!gotBg && acc >= tBg)
            bg := A_Index - 1, gotBg := true
    }
    span := Max(40.0, bg - ink)
    grid := []
    Loop bh {
        ry := raw[A_Index]
        row := []
        Loop bw {
            v := (bg - ry[A_Index]) / span
            row.Push(v < 0 ? 0.0 : (v > 1 ? 1.0 : v))
        }
        grid.Push(row)
    }
    ; Find word runs using rows 1..bh-1 so 1px descenders from "(x2)" above cannot bridge gaps
    rawRuns := []
    inR := false, rs := 0
    Loop bw {
        px := A_Index - 1
        hasInk := false
        py := 2
        while (py <= bh) {
            if (grid[py][px + 1] > 0.35) {
                hasInk := true
                break
            }
            py += 1
        }
        if (hasInk && !inR)
            inR := true, rs := px
        else if (!hasInk && inR) {
            inR := false
            rawRuns.Push([rs, px - 1])
        }
    }
    if inR
        rawRuns.Push([rs, bw - 1])
    ; Merge 1px internal gaps (keeps "House" and "#3 4" together; splits words on >=2 empty cols)
    runs := []
    for r in rawRuns {
        if (runs.Length > 0 && (r[1] - runs[runs.Length][2] - 1) <= 1)
            runs[runs.Length][2] := r[2]
        else
            runs.Push([r[1], r[2]])
    }
    idx := 1
    if (runs.Length > 0 && runs[1][1] <= 4 && (runs[1][2] - runs[1][1]) <= 6) {
        bx := runs[1][1], maxCol := 0.0
        while (bx <= runs[1][2]) {
            cSum := 0.0
            Loop bh
                cSum += grid[A_Index][bx + 1]
            if (cSum / bh > maxCol)
                maxCol := cSum / bh
            bx += 1
        }
        if (maxCol > 0.70)
            idx := 2
    }
    ; Skip optional left border and optional bullet dash '-' (may drop below threshold) before "House"
    while (runs.Length >= idx + 2 && (runs[idx][2] - runs[idx][1]) <= Max(5, Round(bh * 0.8)))
        idx += 1
    if (runs.Length < idx + 1)
        return 0
    gx0 := runs[idx + 1][1], gx1 := runs[idx + 1][2]
    if (gx1 - gx0 < 6)
        return 0
    ; Verify trailing '4' geometry by sweeping subpixel stemX near gx1
    u := (bh - 1) / 6.0
    bestOk := false, bestSc := -9.0, bestStem := gx1
    dx := 0.0
    while (dx <= 1.5) {
        sx := gx1 - dx
        sSum := 0.0, sMin := 1.0
        Loop 7 {
            sv := SampleInk(grid, bh, bw, (A_Index - 1) * u, sx)
            sSum += sv
            if (sv < sMin)
                sMin := sv
        }
        sMean := sSum / 7.0
        p1 := SampleInk(grid, bh, bw, 5.0 * u, sx - u)
        p2 := SampleInk(grid, bh, bw, 5.0 * u, sx - 2.0 * u)
        p3 := SampleInk(grid, bh, bw, 6.0 * u, sx - u)
        p4 := SampleInk(grid, bh, bw, 6.0 * u, sx - 2.0 * u)
        pMax := Max(Max(p1, p2), Max(p3, p4))
        pAvg := (p1 + p2 + p3 + p4) / 4.0
        b0 := SampleInk(grid, bh, bw, 4.0 * u, sx)
        b1 := SampleInk(grid, bh, bw, 4.0 * u, sx - u)
        b2 := SampleInk(grid, bh, bw, 4.0 * u, sx - 2.0 * u)
        b3 := SampleInk(grid, bh, bw, 4.0 * u, sx - 3.0 * u)
        bMin := Min(Min(b0, b1), Min(b2, b3))
        bAvg := (b0 + b1 + b2 + b3) / 4.0
        upGap := Min(SampleInk(grid, bh, bw, u, sx - u), SampleInk(grid, bh, bw, 2.0 * u, sx - u))
        diag := Max(SampleInk(grid, bh, bw, 2.0 * u, sx - 2.0 * u), SampleInk(grid, bh, bw, 2.0 * u, sx - 2.5 * u))
        sc := sMean + bAvg + diag - pAvg - upGap * 0.5
        ok := (sMean >= 0.72 && sMin >= 0.35 && pMax <= 0.45 && pAvg <= 0.25 && bMin >= 0.50 && bAvg >= 0.68 && upGap <= 0.55 && diag >= 0.45 && sc >= 1.85)
        if (ok && (!bestOk || sc > bestSc))
            bestOk := true, bestSc := sc, bestStem := sx
        dx += 0.25
    }
    if !bestOk
        return 0
    ; Locate the '#' -> digit valley right after '#'s right bar
    vFrom := Max(gx0 + 3, Round(gx0 + 4.5 * u))
    vTo := Min(bw - 1, Round(gx0 + 7.2 * u))
    if (vTo < vFrom)
        return 0
    minCol := 9.0, valleyX := vFrom
    vx := vFrom
    while (vx <= vTo) {
        cSum := 0.0
        Loop bh
            cSum += grid[A_Index][vx + 1]
        cm := cSum / bh
        if (cm < minCol)
            minCol := cm, valleyX := vx
        vx += 1
    }
    if (minCol > 0.30)
        return 0
    dStart := valleyX + 1
    ; Verify '#' peak exists immediately left of the valley
    peakL := 0.0
    lx := Max(gx0, valleyX - 3)
    while (lx < valleyX) {
        cSum := 0.0
        Loop bh
            cSum += grid[A_Index][lx + 1]
        cm := cSum / bh
        if (cm > peakL)
            peakL := cm
        lx += 1
    }
    if (peakL < 0.58)
        return 0
    ; Classify prefix before '4': none (#4), '1' (#14), '2' (#24), or '3' (#34)
    relW := (bestStem - dStart) / u
    if (relW >= 2.0 && relW <= 4.1)
        return 4
    if (relW < 2.0)
        return 0
    ; Find best match among 1, 2, 3 allowing slight subpixel horizontal offset
    mse1 := 9.0, mse2 := 9.0, mse3 := 9.0
    for shift in [0.0, 0.5] {
        xBase := dStart + shift
        e1 := 0.0
        Loop 7 {
            r := A_Index
            Loop 2 {
                dv := SampleInk(grid, bh, bw, (r - 1) * u, xBase + (A_Index - 1) * u) - tmpl1[r][A_Index]
                e1 += dv * dv
            }
        }
        e1 /= 14.0
        if (e1 < mse1)
            mse1 := e1
        e2 := 0.0, e3 := 0.0
        Loop 7 {
            r := A_Index
            Loop 4 {
                sv := SampleInk(grid, bh, bw, (r - 1) * u, xBase + (A_Index - 1) * u)
                d2 := sv - tmpl2[r][A_Index], e2 += d2 * d2
                d3 := sv - tmpl3[r][A_Index], e3 += d3 * d3
            }
        }
        e2 /= 28.0, e3 /= 28.0
        if (e2 < mse2)
            mse2 := e2
        if (e3 < mse3)
            mse3 := e3
    }
    bestH := 14, bestE := 9.0, secE := 9.0
    for c in [[14, mse1], [24, mse2], [34, mse3]] {
        if (c[2] < bestE)
            secE := bestE, bestE := c[2], bestH := c[1]
        else if (c[2] < secE)
            secE := c[2]
    }
    if (bestE <= 0.14 && (secE - bestE) >= 0.04)
        return bestH
    return 0
}

; Returns true only when the trailing digit of a row OCR'd as ending in '3' (#3/#13/#23/#33)
; has strongly closed upper-left and lower-left arcs like an '8' (0/108 FP in cross-font tests).
MatchTrailing8As3(pBox, y0, y1, bw) {
    bh := y1 - y0 + 1
    if (bh < 7 || bw < 40)
        return false
    hist := []
    Loop 256
        hist.Push(0)
    raw := []
    Loop bh {
        py := A_Index - 1
        row := []
        Loop bw {
            px := A_Index - 1
            argb := 0
            DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBox, "int", px, "int", y0 + py, "uint*", &argb)
            l := 0.299 * ((argb >> 16) & 0xFF) + 0.587 * ((argb >> 8) & 0xFF) + 0.114 * (argb & 0xFF)
            row.Push(l)
            b := Max(1, Min(256, Round(l) + 1))
            hist[b] += 1
        }
        raw.Push(row)
    }
    total := bw * bh
    tInk := Floor(total * 0.02), tBg := Floor(total * 0.90)
    acc := 0, ink := 0, bg := 255, gotInk := false, gotBg := false
    Loop 256 {
        acc += hist[A_Index]
        if (!gotInk && acc >= tInk)
            ink := A_Index - 1, gotInk := true
        if (!gotBg && acc >= tBg)
            bg := A_Index - 1, gotBg := true
    }
    span := Max(40.0, bg - ink)
    grid := []
    Loop bh {
        ry := raw[A_Index]
        row := []
        Loop bw {
            v := (bg - ry[A_Index]) / span
            row.Push(v < 0 ? 0.0 : (v > 1 ? 1.0 : v))
        }
        grid.Push(row)
    }
    rawRuns := []
    inR := false, rs := 0
    Loop bw {
        px := A_Index - 1
        hasInk := false
        py := 2
        while (py <= bh) {
            if (grid[py][px + 1] > 0.35) {
                hasInk := true
                break
            }
            py += 1
        }
        if (hasInk && !inR)
            inR := true, rs := px
        else if (!hasInk && inR) {
            inR := false
            rawRuns.Push([rs, px - 1])
        }
    }
    if inR
        rawRuns.Push([rs, bw - 1])
    runs := []
    for r in rawRuns {
        if (runs.Length > 0 && (r[1] - runs[runs.Length][2] - 1) <= 1)
            runs[runs.Length][2] := r[2]
        else
            runs.Push([r[1], r[2]])
    }
    idx := 1
    if (runs.Length > 0 && runs[1][1] <= 4 && (runs[1][2] - runs[1][1]) <= 6) {
        bx := runs[1][1], maxCol := 0.0
        while (bx <= runs[1][2]) {
            cSum := 0.0
            Loop bh
                cSum += grid[A_Index][bx + 1]
            if (cSum / bh > maxCol)
                maxCol := cSum / bh
            bx += 1
        }
        if (maxCol > 0.70)
            idx := 2
    }
    while (runs.Length >= idx + 2 && (runs[idx][2] - runs[idx][1]) <= Max(5, Round(bh * 0.8)))
        idx += 1
    if (runs.Length < idx + 1)
        return false
    gx0 := runs[idx + 1][1], gx1 := runs[idx + 1][2]
    if (gx1 - gx0 < 6)
        return false
    ; Trim blank top/bottom rows strictly within the number run so vertical ratios match digit height
    yTop := 0, yBot := bh - 1
    while (yTop < yBot) {
        mx := 0.0, px := gx0
        while (px <= gx1) {
            if (grid[yTop + 1][px + 1] > mx)
                mx := grid[yTop + 1][px + 1]
            px += 1
        }
        if (mx >= 0.35)
            break
        yTop += 1
    }
    while (yBot > yTop) {
        mx := 0.0, px := gx0
        while (px <= gx1) {
            if (grid[yBot + 1][px + 1] > mx)
                mx := grid[yBot + 1][px + 1]
            px += 1
        }
        if (mx >= 0.35)
            break
        yBot -= 1
    }
    gh := yBot - yTop + 1
    if (gh < 7)
        return false
    u := (gh - 1) / 6.0
    sFrom := Max(gx0 + 1, gx1 - Round(5.2 * u))
    sTo := Max(sFrom, gx1 - Round(2.8 * u))
    minCol := 9.0, valX := sFrom
    vx := sFrom
    while (vx <= sTo) {
        cSum := 0.0, py := yTop
        while (py <= yBot) {
            cSum += grid[py + 1][vx + 1]
            py += 1
        }
        cm := cSum / gh
        if (cm <= minCol)
            minCol := cm, valX := vx
        vx += 1
    }
    if (minCol > 0.35)
        return false
    dL := valX + 1
    bestUp := 0.0, bestLo := 0.0
    ox := 0.0
    while (ox <= 0.81) {
        lx := dL + ox
        up := Max(SampleInk(grid, bh, bw, yTop + 1.6 * u, lx), SampleInk(grid, bh, bw, yTop + 2.0 * u, lx))
        lo := Max(SampleInk(grid, bh, bw, yTop + 4.0 * u, lx), SampleInk(grid, bh, bw, yTop + 4.4 * u, lx))
        if (Min(up, lo) >= 0.45 && Min(up, lo) > Min(bestUp, bestLo))
            bestUp := up, bestLo := lo
        ox += 0.2
    }
    return (bestUp >= 0.55 && bestLo >= 0.55)
}

ExtractOcrQty(rawTexts) {
    qtyVotes := Map()
    for txt in rawTexts {
        if RegExMatch(txt, "i)(?:\(\s*[x\x{00D7}*t]|[x\x{00D7}*])\s*([0-9IlOSBiszZ]+)\)?", &c) {
            cd := OcrDigits(c[1])
            if (IsInteger(cd) && Integer(cd) >= 1 && Integer(cd) <= 9) {
                q := Integer(cd)
                qtyVotes[q] := qtyVotes.Has(q) ? qtyVotes[q] + 1 : 1
            }
        }
    }
    bestQ := 1, bestV := 0
    for q, vc in qtyVotes {
        if (vc > bestV || (vc = bestV && q > bestQ))
            bestQ := q, bestV := vc
    }
    return bestQ
}

ReadListRows(list, &traceLog := "", stopAtHouse := 0) {
    if !EnsureGdip()
        return 0
    r := GameRect()
    bx0 := Round(r.x + r.w * 0.874), by0 := Round(r.y + r.h * 0.145)
    bw := Round(r.w * 0.114), bh := Round(r.h * 0.295)
    hbm := OCR.CreateHBitmap(bx0, by0, bw, bh, 0, 1)
    pBox := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBox) || !pBox)
        return 0
    bands := []
    try {
        xStart := Round(bw * 0.05), xEnd := Round(bw * 0.86)
        scanW := xEnd - xStart + 1
        minDark := Max(4, Round(bw * 0.075)), maxDark := Max(25, Round(bw * 0.55))
        minCream := Max(10, Round(bw * 0.14))
        minTitleRed := Max(18, Round(scanW * 0.27))
        minTitleHiRed := Max(10, Round(scanW * 0.22))
        minTitleCream := Max(6, Round(scanW * 0.10))
        minScrollFill := Round(scanW * 0.72)
        borderDark := Round(scanW * 0.85)
        maxGreen := Max(4, Round(scanW * 0.05))
        inBand := false, rStart := 0, titleRows := 0, sawTitle := false, bgRows := 0, sawScrollBg := false
        loop bh {
            py := A_Index - 1
            dark := 0, red := 0, hiRed := 0, cream := 0, green := 0
            x := xStart
            while (x <= xEnd) {
                argb := 0
                DllCall("gdiplus\GdipBitmapGetPixel", "ptr", pBox, "int", x, "int", py, "uint*", &argb)
                rC := (argb >> 16) & 0xFF, gC := (argb >> 8) & 0xFF, bC := argb & 0xFF
                if (0.299 * rC + 0.587 * gC + 0.114 * bC < 155)
                    dark += 1
                if (rC > gC + 40 && rC > bC + 40) {
                    red += 1
                    if (rC >= 165)
                        hiRed += 1
                }
                if (rC >= 220 && gC >= 205 && bC >= 175 && rC >= bC + 15)
                    cream += 1
                if (gC > rC + 20 && gC > bC + 15)
                    green += 1
                x += 1
            }
            if (!sawTitle) {
                if (green < maxGreen && red >= minTitleRed && hiRed >= minTitleHiRed && cream >= minTitleCream && (red + cream) >= minScrollFill) {
                    titleRows += 1
                    if (titleRows >= 2)
                        sawTitle := true, bgRows := 0, sawScrollBg := false
                } else {
                    titleRows := 0
                }
            } else if (!sawScrollBg) {
                ; require clean cream scroll padding below the red ribbon so roof/tree scenery cannot look like house rows
                if (cream >= minScrollFill && dark < 4 && red < 5 && green < maxGreen) {
                    bgRows += 1
                    if (bgRows >= 2)
                        sawScrollBg := true
                } else if (green >= maxGreen) {
                    sawTitle := false, titleRows := 0, bgRows := 0
                }
            }
            ; stop at the scroll's bottom dark outline so scenery below cannot be counted as house rows
            if (sawTitle && red < 5 && dark >= borderDark) {
                if (inBand && py - rStart >= 4)
                    bands.Push([rStart, py - 1])
                inBand := false
                if (bands.Length > 0)
                    break
                sawTitle := false, titleRows := 0, bgRows := 0, sawScrollBg := false
            }
            isText := (sawTitle && sawScrollBg && cream >= minCream && dark >= minDark && dark < maxDark && red < 5 && green < maxGreen && (cream + dark) >= minScrollFill)
            if (isText && !inBand)
                inBand := true, rStart := py
            else if (!isText && inBand) {
                inBand := false
                if (py - rStart >= 4)
                    bands.Push([rStart, py - 1])
            }
        }
        if (inBand && bh - rStart >= 4)
            bands.Push([rStart, bh - 1])
        ; A faint top pixel row can drop out of a band. Digit widths are measured relative to row
        ; height, so a 6px row made a single "8" look two digits wide (and it became #10).
        fullRow := Round(r.h * 7 / 768)
        for b in bands
            if (b[2] - b[1] + 1 < fullRow)
                b[1] := Max(0, b[2] - fullRow + 1)
        baseScale := 4 * 1080 / r.h
        rowInfo := []
        earlyStop := false
        ShapeRejects().Clear()
        for rowIdx, b in bands {
            fyBand := (by0 - r.y + Max(0, b[1] - 1)) / r.h
            fhBand := (b[2] - b[1] + 3) / r.h
            matched := false
            info := {rowIdx: rowIdx, b: b, house: 0, qty: 1, hasHash: false, voteCount: 0, modeCount: 0, via: "miss", votes: Map(), voteClasses: Map(), smoothVotes: Map(), hashVotes: Map(), unsplitVotes: Map(), strongVotes: Map(), firstIdx: Map(), bestQty: Map(), rowTexts: []}
            votes := info.votes, voteClasses := info.voteClasses, smoothVotes := info.smoothVotes, hashVotes := info.hashVotes, unsplitVotes := info.unsplitVotes, strongVotes := info.strongVotes, firstIdx := info.firstIdx, bestQty := info.bestQty, rowTexts := info.rowTexts
            passes := [[1150, 1.250, 0, 7], [0, 1.250, 0, 7], [0, 1.250, 3, 7], [120, 0.833, 0, 7], [1150, 1.111, 0, 7], [0, 1.111, 3, 7], [120, 0.833, 3, 7], [1150, 1.250, 3, 7], [1115, 1.000, 3, 7], [1115, 0.833, 3, 7], [105, 0.556, 3, 7], [85, 0.833, 3, 5]]
            for pass in passes {
                pIdx := A_Index
                sc := Min(12.0, Max(2.4, baseScale * pass[2]))
                res := ReadAreaSmooth(0.874, fyBand, 0.112, fhBand, sc, pass[1], 1.00, pass[4], 24, pass[3], 0.9325)
                snap := ParseListResult(res, false)
                if (snap.rawText != "") {
                    rowTexts.Push(snap.rawText)
                    if (Cfg.trace || Cfg.traceOcrFail)
                        traceLog .= " [R" rowIdx "p" pIdx ":" StrReplace(snap.rawText, "`n", " | ") "]"
                }
                if (pass[3] > 0 && RegExMatch(snap.rawText, "#\s*[1-3]\s+[0-9]"))
                    continue
                if (snap.list.Count > 0) {
                    cls := (pass[1] = 0) ? "s" : (pass[1] >= 1000 ? "c" : "b")
                    for k, v in snap.list {
                        votes[k] := votes.Has(k) ? votes[k] + 1 : 1
                        if (pass[1] = 0)
                            smoothVotes[k] := smoothVotes.Has(k) ? smoothVotes[k] + 1 : 1
                        if (pass[3] = 0)
                            unsplitVotes[k] := unsplitVotes.Has(k) ? unsplitVotes[k] + 1 : 1
                        if (pass[1] = 0 || pass[1] = 1150)
                            strongVotes[k] := strongVotes.Has(k) ? strongVotes[k] + 1 : 1
                        if !firstIdx.Has(k)
                            firstIdx[k] := pIdx
                        if (snap.hasHash.Has(k))
                            hashVotes[k] := hashVotes.Has(k) ? hashVotes[k] + 1 : 1
                        if !voteClasses.Has(k)
                            voteClasses[k] := Map()
                        voteClasses[k][cls] := 1
                        bestQty[k] := bestQty.Has(k) ? Max(bestQty[k], v) : v
                    }
                    topH := 0, topV := 0, topC := 0, secV := 0
                    for k, vc in votes {
                        cc := voteClasses[k].Count
                        if (vc > topV || (vc = topV && cc > topC))
                            secV := topV, topH := k, topV := vc, topC := cc
                        else if (vc > secV)
                            secV := vc
                    }
                    ; fast exit when 2+ contrast modes agree with no rival, or decisive lead
                    if (topH >= 1 && topH <= 3 && pIdx < 8)
                        continue    ; "#3" may really be "#37"/"#27"/"#17" with a lost thin 7: keep reading
                    if ((topV >= 2 && topC >= 2 && secV = 0) || (topV >= 4 && topV >= secV + 2 && topC >= 2))
                        break
                }
            }
            if (votes.Count > 0) {
                winH := 0, winV := -1, winHasH := -1, winC := -1, winS := -1, winU := -1, winSt := -1, winF := 999
                for k, vc in votes {
                    hh := hashVotes.Has(k) ? 1 : 0
                    cc := voteClasses[k].Count
                    sv := smoothVotes.Has(k) ? smoothVotes[k] : 0
                    uv := unsplitVotes.Has(k) ? unsplitVotes[k] : 0
                    stv := strongVotes.Has(k) ? strongVotes[k] : 0
                    fi := firstIdx.Has(k) ? firstIdx[k] : 999
                    ; tie-break by hash -> contrast modes -> smooth -> unsplit -> non-eroded (0/1150) -> earliest pass (never numeric key order!)
                    better := (vc > winV)
                    if (!better && vc = winV) {
                        if (hh != winHasH)
                            better := (hh > winHasH)
                        else if (cc != winC)
                            better := (cc > winC)
                        else if (sv != winS)
                            better := (sv > winS)
                        else if (uv != winU)
                            better := (uv > winU)
                        else if (stv != winSt)
                            better := (stv > winSt)
                        else if (fi != winF)
                            better := (fi < winF)
                    }
                    if better
                        winH := k, winV := vc, winHasH := hh, winC := cc, winS := sv, winU := uv, winSt := stv, winF := fi
                }
                ; a repeated '#NN' read beats a winner that never kept its '#' (split passes can turn 36 into 16)
                if !hashVotes.Has(winH) {
                    bestHash := 0, bestHashV := 1
                    for k, n in hashVotes {
                        if (n > bestHashV)
                            bestHash := k, bestHashV := n
                    }
                    if bestHash {
                        LogLine("Vote fix: #" bestHash " kept its '#' in " bestHashV " reads - using it over #" winH)
                        winH := bestHash, winV := votes[winH], winHasH := 1, winC := voteClasses[winH].Count
                    }
                }
                if (winH >= 1 && winH <= 3 && votes.Has(winH * 10 + 7) && hashVotes.Has(winH * 10 + 7)) {
                    LogLine("TRACE row " rowIdx ": #" winH " had a '#" (winH * 10 + 7) "' read in another pass - using #" (winH * 10 + 7))
                    bestQty[winH * 10 + 7] := Max(bestQty[winH * 10 + 7], bestQty[winH])
                    winH := winH * 10 + 7
                    winV := votes[winH], winHasH := 1, winC := voteClasses[winH].Count
                }
                if (Mod(winH, 10) != 4 && (winC = 1 || !hashVotes.Has(winH)) && (h4 := MatchHouseEndsIn4(pBox, b[1], b[2], bw))) {
                    q4 := Max(bestQty[winH], ExtractOcrQty(rowTexts))
                    info.house := h4, info.qty := q4, info.hasHash := hashVotes.Has(h4), info.voteCount := votes.Has(h4) ? votes[h4] : 0, info.modeCount := voteClasses.Has(h4) ? voteClasses[h4].Count : 0, info.via := "g4"
                    if (Cfg.trace || Cfg.traceOcrFail)
                        traceLog .= " [R" rowIdx "g4:#" h4 (q4 > 1 ? "x" q4 : "") "]"
                } else if ((winH = 3 || winH = 13 || winH = 23 || winH = 33) && MatchTrailing8As3(pBox, b[1], b[2], bw)) {
                    info.house := winH + 5, info.qty := bestQty[winH], info.hasHash := (winHasH = 1), info.voteCount := winV, info.modeCount := winC, info.via := "g8"
                    if (Cfg.trace || Cfg.traceOcrFail)
                        traceLog .= " [R" rowIdx "g8:#" (winH + 5) "]"
                } else {
                    info.house := winH, info.qty := bestQty[winH], info.hasHash := (winHasH = 1), info.voteCount := winV, info.modeCount := winC, info.via := "ocr"
                }
                matched := true
            }
            if (!matched && (h4 := MatchHouseEndsIn4(pBox, b[1], b[2], bw))) {
                q4 := ExtractOcrQty(rowTexts)
                info.house := h4, info.qty := q4, info.via := "g4"
                matched := true
                if (Cfg.trace || Cfg.traceOcrFail)
                    traceLog .= " [R" rowIdx "g4:#" h4 (q4 > 1 ? "x" q4 : "") "]"
            }
            if !matched {
                ; retry without the 1px top pad so the 'y' descender in "Delivery List" cannot clip row 1 digits
                fyNoTop := (by0 - r.y + b[1]) / r.h
                fhNoTop := (b[2] - b[1] + 2) / r.h
                nVotes := Map(), nClasses := Map(), nSmooth := Map(), nHash := Map(), nUnsplit := Map(), nFirst := Map(), nQty := Map()
                for pass in [[0, 1.111, 0, 7, 1.2], [0, 0.694, 0, 7, 1.0], [140, 0.694, 0, 7, 1.2], [0, 1.111, 3, 7, 1.2], [0, 0.694, 3, 7, 1.0], [140, 0.694, 3, 7, 1.2]] {
                    pIdx := A_Index
                    sc := Min(12.0, Max(2.4, baseScale * pass[2]))
                    res := ReadAreaSmooth(0.874, fyNoTop, 0.112, fhNoTop, sc, pass[1], pass[5], pass[4], 24, pass[3], 0.9325)
                    snap := ParseListResult(res, false)
                    if (snap.rawText != "") {
                        rowTexts.Push(snap.rawText)
                        if (Cfg.trace || Cfg.traceOcrFail)
                            traceLog .= " [R" rowIdx "n" pIdx ":" StrReplace(snap.rawText, "`n", " | ") "]"
                    }
                    if (pass[3] > 0 && RegExMatch(snap.rawText, "#\s*[1-3]\s+[0-9]"))
                        continue
                    if (snap.list.Count > 0) {
                        cls := (pass[1] = 0) ? "s" : "b"
                        for k, v in snap.list {
                            nVotes[k] := nVotes.Has(k) ? nVotes[k] + 1 : 1
                            if (pass[1] = 0)
                                nSmooth[k] := nSmooth.Has(k) ? nSmooth[k] + 1 : 1
                            if (pass[3] = 0)
                                nUnsplit[k] := nUnsplit.Has(k) ? nUnsplit[k] + 1 : 1
                            if !nFirst.Has(k)
                                nFirst[k] := pIdx
                            if (snap.hasHash.Has(k))
                                nHash[k] := nHash.Has(k) ? nHash[k] + 1 : 1
                            if !nClasses.Has(k)
                                nClasses[k] := Map()
                            nClasses[k][cls] := 1
                            nQty[k] := nQty.Has(k) ? Max(nQty[k], v) : v
                        }
                        topV := 0, topC := 0, secV := 0
                        for k, vc in nVotes {
                            cc := nClasses[k].Count
                            if (vc > topV || (vc = topV && cc > topC))
                                secV := topV, topV := vc, topC := cc
                            else if (vc > secV)
                                secV := vc
                        }
                        if (topV >= 2 && topC >= 2 && secV = 0)
                            break
                    }
                }
                if (nVotes.Count > 0) {
                    info.votes := nVotes, info.voteClasses := nClasses, info.smoothVotes := nSmooth, info.hashVotes := nHash, info.unsplitVotes := nUnsplit, info.strongVotes := nSmooth, info.firstIdx := nFirst, info.bestQty := nQty
                    winH := 0, winV := -1, winHasH := -1, winC := -1, winS := -1, winU := -1, winF := 999
                    for k, vc in nVotes {
                        hh := nHash.Has(k) ? 1 : 0
                        cc := nClasses[k].Count
                        sv := nSmooth.Has(k) ? nSmooth[k] : 0
                        uv := nUnsplit.Has(k) ? nUnsplit[k] : 0
                        fi := nFirst.Has(k) ? nFirst[k] : 999
                        better := (vc > winV)
                        if (!better && vc = winV) {
                            if (hh != winHasH)
                                better := (hh > winHasH)
                            else if (cc != winC)
                                better := (cc > winC)
                            else if (sv != winS)
                                better := (sv > winS)
                            else if (uv != winU)
                                better := (uv > winU)
                            else if (fi != winF)
                                better := (fi < winF)
                        }
                        if better
                            winH := k, winV := vc, winHasH := hh, winC := cc, winS := sv, winU := uv, winF := fi
                    }
                    if ((winH = 3 || winH = 13 || winH = 23 || winH = 33) && MatchTrailing8As3(pBox, b[1], b[2], bw)) {
                        info.house := winH + 5, info.qty := nQty[winH], info.hasHash := (winHasH = 1), info.voteCount := winV, info.modeCount := winC, info.via := "ng8"
                        if (Cfg.trace || Cfg.traceOcrFail)
                            traceLog .= " [R" rowIdx "ng8:#" (winH + 5) "]"
                    } else {
                        info.house := winH, info.qty := nQty[winH], info.hasHash := (winHasH = 1), info.voteCount := winV, info.modeCount := winC, info.via := "ocr"
                    }
                } else if (Cfg.trace || Cfg.traceOcrFail) {
                    traceLog .= " [R" rowIdx "miss:y" b[1] ".." b[2] "]"
                }
            }
            if (info.house > 0) {
                seen := info.house
                info.house := FixHouseByShape(seen, pBox, b[1], b[2], bw)
                if (info.house != seen && info.house > 0)
                    info.via := "shape"
            }
            rowInfo.Push(info)
            if (info.house > 0) {
                others := []
                for k, _ in info.votes
                    if (k != info.house)
                        others.Push(k)
                St.rowAlts[info.house] := others
            }
            if (stopAtHouse > 0 && info.house = stopAtHouse) {
                earlyStop := true
                break
            }
        }
        if (!earlyStop && rowInfo.Length >= 2)
            ResolveSortedListRows(rowInfo, pBox, bw, &traceLog)
        list.Clear()
        for info in rowInfo {
            if (info.house > 0)
                list[info.house] := list.Has(info.house) ? Max(list[info.house], info.qty) : info.qty
        }
    } finally {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBox)
    }
    return bands.Length
}

RowAnchorWeight(info) {
    if (info.house <= 0)
        return 0
    if (info.via = "g4")
        return 6 + (info.votes.Has(info.house) ? Min(info.voteCount, 3) : 0)
    if (info.via = "g8" || info.via = "ng8" || info.via = "shape")
        return 6
    return (info.hasHash ? 5 : 0) + info.modeCount * 3 + Min(info.voteCount, 4)
}

IsStrongAnchor(info) {
    return (info.via = "g4" || info.via = "g8" || info.via = "ng8" || info.via = "shape" || info.hasHash || info.modeCount >= 2)
}

ExtractHouseTokenForRevote(rawText) {
    txt := Trim(RegExReplace(rawText, "[\r\n]+", " "))
    if (txt = "")
        return ""
    clean := RegExReplace(txt, "i)[\(\[\{].*$|(?<!#)(?:^|\s)[Ilitf1|(\x{2018}\x{201C}]?[x\x{00D7}*]\s*[0-9IlOSBiszZ]+[\)\]\}]?.*$|(?<=[0-9IlOSBiszZqQ])[rftx\x{00D7}*][x\x{00D7}*]?[0-9IlOSBiszZ]+.*$|(?<=[0-9]{2})[A-Za-z]+\)\s*$", "")
    clean := RegExReplace(clean, "(#\s*[0-9A-Za-z])['\x{2018}\x{2019}\x{60}]([0-9A-Za-z])", "$1$2")
    clean := RegExReplace(clean, "i)(#\s*[1-3])\s+([0-9])", "$1$2")
    tok := ""
    if RegExMatch(clean, "#\s*([0-9A-Za-z]{1,3})\s*$", &m)
        tok := m[1]
    else if RegExMatch(clean, "i)H[^0-9#\s]{3,5}\s+([0-9A-Za-z]{1,3})\s*$", &m)
        tok := m[1]
    else
        return ""
    ; Reject lone I/l/i/| artifacts (commonly misread '#' or clipped vertical strokes, never a standalone house digit)
    if RegExMatch(tok, "^[Il|i]+$")
        return ""
    tok := StrReplace(StrReplace(OcrDigits(tok), "q", "4", true), "Q", "4", true)
    if (StrLen(tok) = 3) {
        if RegExMatch(tok, "^[04789][0-9]{2}$")
            tok := SubStr(tok, 2)
        else if RegExMatch(tok, "^[1-3]14$")
            tok := SubStr(tok, 1, 1) "4"
        else
            return ""
    }
    if !RegExMatch(tok, "[0-9]")
        return ""
    return tok
}

ScoreTokenAgainstHouse(tok, house) {
    ; there is no house 0: a lone "0" is nearly always an 8 whose middle bar was lost
    if (tok = "0")
        return house = 8 ? 3 : (house = 6 || house = 9 || Mod(house, 10) = 0) ? 1 : 0
    hs := String(house)
    if (tok = hs)
        return 5
    if (StrLen(hs) = 2) {
        if (StrLen(tok) = 2) {
            pts := 0
            if (SubStr(tok, 2, 1) = SubStr(hs, 2, 1))
                pts += 2
            if (SubStr(tok, 1, 1) = SubStr(hs, 1, 1))
                pts += 2
            return pts
        }
        if (StrLen(tok) = 1) {
            ; A lone "1" often comes from a clipped "#" or tens digit "1_"; never let it uniquely pick #11.
            if (tok = "1")
                return (SubStr(hs, 1, 1) = "1" || SubStr(hs, 2, 1) = "1") ? 1 : 0
            if (tok = SubStr(hs, 2, 1))
                return 2
            if (tok = SubStr(hs, 1, 1))
                return 1
        }
    } else if (StrLen(hs) = 1 && StrLen(tok) = 2 && SubStr(tok, 2, 1) = hs) {
        return 1
    }
    return 0
}

RevoteHouseInRange(info, rowLo, rowHi, pBox, bw, leftStrong, rightStrong) {
    scores := Map()
    onlyH := 0
    h := rowLo
    while (h <= rowHi) {
        if Data.houses.Has(h) {
            scores[h] := 0
            onlyH := h
        }
        h += 1
    }
    shape := NumberShape(pBox, info.b[1], info.b[2], bw)
    blocked := []
    for cand, _ in scores {
        if !ShapeAllows(shape, cand)
            blocked.Push(cand)
    }
    for cand in blocked
        scores.Delete(cand)
    for cand, _ in scores
        onlyH := cand
    if (scores.Count = 0)
        return {house: 0, score: 0, second: 0, via: "none"}
    for cand, _ in scores {
        if info.votes.Has(cand) {
            scores[cand] += info.votes[cand] * 3
                + (info.hashVotes.Has(cand) ? 4 : 0)
                + (info.voteClasses.Has(cand) && info.voteClasses[cand].Count >= 2 ? 2 : 0)
        }
    }
    for rawText in info.rowTexts {
        tok := ExtractHouseTokenForRevote(rawText)
        if (tok = "")
            continue
        for cand, _ in scores
            scores[cand] += ScoreTokenAgainstHouse(tok, cand)
    }
    hasCand4 := false
    for cand, _ in scores {
        if (Mod(cand, 10) = 4) {
            hasCand4 := true
            break
        }
    }
    if (hasCand4 && pBox && (h4 := MatchHouseEndsIn4(pBox, info.b[1], info.b[2], bw)) && scores.Has(h4))
        scores[h4] += 6
    bestH := 0, bestS := -1, secS := -1
    for cand, sc in scores {
        if (sc > bestS)
            secS := bestS, bestH := cand, bestS := sc
        else if (sc > secS)
            secS := sc
    }
    if (secS < 0)
        secS := 0
    if (bestS > 0 && bestS > secS)
        return {house: bestH, score: bestS, second: secS, via: "revote"}
    if (scores.Count = 1 && leftStrong && rightStrong)
        return {house: onlyH, score: 0, second: 0, via: "gap1"}
    return {house: 0, score: bestS, second: secS, via: "ambig"}
}

; Delivery List rows are always strictly ascending (lowest -> highest house #).
; Keep the highest-confidence strictly increasing subsequence as anchors and
; revote any out-of-order or missed row purely within its valid neighbor bounds.
ResolveSortedListRows(rowInfo, pBox, bw, &traceLog) {
    n := rowInfo.Length
    if (n < 2)
        return
    dp := [], prev := []
    dp.Length := n, prev.Length := n
    bestEnd := 0, bestW := 0
    loop n {
        i := A_Index
        dp[i] := 0, prev[i] := 0
        hi := rowInfo[i].house
        if (hi <= 0)
            continue
        wi := RowAnchorWeight(rowInfo[i])
        dp[i] := wi
        j := 1
        while (j < i) {
            hj := rowInfo[j].house
            if (hj > 0 && hj < hi && dp[j] + wi > dp[i])
                dp[i] := dp[j] + wi, prev[i] := j
            j += 1
        }
        if (dp[i] > bestW)
            bestW := dp[i], bestEnd := i
    }
    if (bestEnd = 0)
        return
    isAnchor := Map()
    cur := bestEnd
    while (cur > 0) {
        isAnchor[cur] := true
        cur := prev[cur]
    }
    if (isAnchor.Count = n)
        return
    if (isAnchor.Count = 1 && !IsStrongAnchor(rowInfo[bestEnd]))
        return
    maxHouse := 0
    for h, _ in Data.houses {
        if (h > maxHouse)
            maxHouse := h
    }
    idx := 1
    while (idx <= n) {
        if isAnchor.Has(idx) {
            idx += 1
            continue
        }
        spanStart := idx
        while (idx <= n && !isAnchor.Has(idx))
            idx += 1
        spanEnd := idx - 1
        leftIdx := spanStart - 1
        rightIdx := idx
        leftH := (leftIdx >= 1) ? rowInfo[leftIdx].house : 0
        rightH := (rightIdx <= n) ? rowInfo[rightIdx].house : maxHouse + 1
        leftStrong := (leftIdx >= 1 && IsStrongAnchor(rowInfo[leftIdx]))
        rightStrong := (rightIdx <= n && IsStrongAnchor(rowInfo[rightIdx]))
        curLo := leftH + 1
        k := spanStart
        while (k <= spanEnd) {
            info := rowInfo[k]
            oldH := info.house
            remainAfter := spanEnd - k
            rowLo := curLo
            rowHi := rightH - 1 - remainAfter
            if (rowLo > rowHi) {
                if !IsStrongAnchor(info) {
                    info.house := 0
                    if (Cfg.trace || Cfg.traceOcrFail)
                        traceLog .= " [R" info.rowIdx "drop:#" oldH "(nogap=" rowLo ".." rowHi ")]"
                }
                k += 1
                continue
            }
            res := RevoteHouseInRange(info, rowLo, rowHi, pBox, bw, leftStrong, rightStrong)
            if (res.house > 0) {
                info.house := res.house
                info.qty := Max(info.qty, ExtractOcrQty(info.rowTexts))
                info.via := res.via
                curLo := res.house + 1
                if (Cfg.trace || Cfg.traceOcrFail)
                    traceLog .= " [R" info.rowIdx res.via ":#" res.house "(from #" oldH ", " rowLo ".." rowHi ", s=" res.score "/" res.second ")]"
            } else {
                info.house := 0
                curLo := rowLo + 1
                if (Cfg.trace || Cfg.traceOcrFail)
                    traceLog .= " [R" info.rowIdx "drop:#" oldH "(bounds=" rowLo ".." rowHi ", s=" res.score "/" res.second ")]"
            }
            k += 1
        }
    }
}

ReadListSpec(spec) {
    r := GameRect()
    baseScale := 4 * 1080 / r.h
    listScale := Min(12.0, Max(2.4, baseScale * spec[5]))
    allowBare := (spec.Length >= 9 && spec[9])
    pad := allowBare ? 28 : -1
    if (spec[6] < 0)
        result := ReadArea(spec[1], spec[2], spec[3], spec[4], Round(listScale))
    else
        result := ReadAreaSmooth(spec[1], spec[2], spec[3], spec[4], listScale, spec[6], spec[7], spec[8], pad)
    return ParseListResult(result, allowBare)
}

; returns Map(houseNumber -> gift count)
ReadList() {
    list := Map()
    maxRaw := 0
    fullMaxRaw := 0
    lastTrace := ""
    lastRowMax := 0
    Loop 2 {
        traceLog := ""
        rowMax := ReadListRows(list, &traceLog)
        if (rowMax > lastRowMax)
            lastRowMax := rowMax
        if (rowMax > maxRaw)
            maxRaw := rowMax
        if (rowMax > fullMaxRaw)
            fullMaxRaw := rowMax
        ; only fall back to unsplit multi-row specs when dynamic row reader missed a row
        sawAnyScroll := (rowMax > 0)
        if (list.Count = 0 || list.Count < maxRaw) {
            for spec in ListScanSpecs() {
                if (spec.Length >= 9 && spec[9] && maxRaw = 0)
                    continue
                snap := ReadListSpec(spec)
                if ((Cfg.trace || Cfg.traceOcrFail) && A_Index > 0)
                    traceLog .= " [" A_Index ":" StrReplace(snap.rawText, "`n", " | ") "]"
                if (snap.sawHeader || snap.rawHouses > 0 || snap.list.Count > 0)
                    sawAnyScroll := true
                if (snap.rawHouses > maxRaw)
                    maxRaw := snap.rawHouses
                if (spec[4] >= 0.05 && snap.rawHouses > fullMaxRaw)
                    fullMaxRaw := snap.rawHouses
                for bad, _ in ShapeRejects() {
                    if snap.list.Has(bad)
                        snap.list.Delete(bad)
                }
                if (list.Count = 0 && snap.list.Count > 0 && snap.list.Count >= maxRaw) {
                    list := snap.list
                    break
                }
                for k, v in snap.list {
                    if list.Has(k)
                        continue
                    ; never let an unsplit fallback add a 1-digit prefix (e.g. #2) of an already-parsed 2-digit house (#24/#26)
                    if (k >= 1 && k <= 3) {
                        hasPrefix := false
                        for ek, _ in list {
                            if (ek >= k * 10 && ek < (k + 1) * 10) {
                                hasPrefix := true
                                break
                            }
                        }
                        if hasPrefix
                            continue
                    }
                    list[k] := v
                }
                if (maxRaw = 0 && !sawAnyScroll)
                    break
                if (list.Count > 0 && list.Count >= maxRaw && (spec[4] >= 0.05 || (fullMaxRaw > 0 && list.Count >= fullMaxRaw)))
                    break
            }
        }
        if (list.Count > maxRaw && maxRaw > 0) {
            for d in [1, 2, 3] {
                if (list.Has(d)) {
                    for k, _ in list {
                        if (k >= d * 10 && k < (d + 1) * 10) {
                            list.Delete(d)
                            break
                        }
                    }
                }
            }
        }
        if (Cfg.trace && list.Count > 0)
            LogLine("TRACE ReadList ok=" list.Count " raw=" maxRaw " full=" fullMaxRaw traceLog)
        if (!list.Count && A_Index = 1 && EnsureClassGuiClosed()) {
            Nap(100)
            continue
        }
        if (!list.Count && !sawAnyScroll) {
            if Cfg.trace
                LogLine("TRACE ReadList empty" traceLog)
            break
        }
        if (Cfg.trace && (list.Count = 0 || list.Count < maxRaw)) {
            if (list.Count = 0 && A_Index = 2)
                LogLine("TRACE ReadList empty" traceLog)
            FlushFrames()
            try {
                dir := DebugFramesDir()
                if !St.dirReset {
                    DirCreate dir
                    try FileDelete dir "\*.png"
                    St.dirReset := true
                }
                r := GameRect()
                hbm := OCR.CreateHBitmap(Round(r.x + r.w * 0.855), Round(r.y + r.h * 0.145), Round(r.w * 0.145), Round(r.h * 0.295), 0, 1)
                SaveHBitmapPng(hbm, dir "\fail_list.png")
            }
        }
        if (Cfg.traceOcrFail && (list.Count = 0 || (maxRaw > 0 && list.Count < maxRaw))) {
            reason := (list.Count = 0) ? "unreadable_list (0/" maxRaw " rows)" : "partial_list (" list.Count "/" maxRaw " rows)"
            SaveFailedOcr(reason, FormatHouseList(list), traceLog)
        }
        lastTrace := traceLog
        if list.Count
            break
        Nap(100)
    }
    St.lastListTrace := lastTrace
    St.lastListHouses := FormatHouseList(list)
    if (maxRaw > 0) {
        St.lastRawHouses := maxRaw
        St.rawCountExact := (lastRowMax > 0 && lastRowMax >= maxRaw)
    } else if (list.Count > 0) {
        St.lastRawHouses := Max(St.lastRawHouses, list.Count)
        St.rawCountExact := false
    } else {
        St.lastRawHouses := 0
        St.rawCountExact := false
    }
    return list
}

AxeToastState(text) {
    if (text = "")
        return ""
    ; Reject "unequipped" variants FIRST (including split "Un equipped", "un-equipped", "ln equipped", "nequipped")
    if RegExMatch(text, "i)(?:^|[\s\-_'.,!])(?:[uvl1i]n|n)[\s\-_']*e?qu?[il1]p")
        return "unequipped"
    if RegExMatch(text, "i)\bequ?[il1]pp?ed\b.{0,45}(?:\b[a4]x[eoc3]?|\bmega\s*[a4]?x)")
        return "equipped"
    return ""
}

AxeEquippedTextMatch(text) => (AxeToastState(text) = "equipped")

ReadAxeToast() {
    scale := Min(3, Max(2.0, 2.0 * 1080 / GameRect().h))
    return ReadAreaSmooth(0.18, 0.77, 0.64, 0.105, scale).Text
}

; Isolates white toast text with dark border (maps crisp white fill -> black ink on white bg)
ReadAxeToastWhite() {
    if St.stop
        throw StopRun("stop")
    if !EnsureGdip()
        return ""
    r := GameRect()
    rx0 := Round(r.x + r.w * 0.18), ry0 := Round(r.y + r.h * 0.77)
    w := Round(r.w * 0.64), h := Round(r.h * 0.105)
    scale := Min(3.0, Max(2.0, 2.0 * 1080 / r.h))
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
    scale := Min(3, Max(2.0, 2.0 * 1080 / GameRect().h))
    soft := ReadAreaSmooth(0.18, 0.77, 0.64, 0.105, scale, 1).Text
    if (soft != "")
        lastText := soft
    s3 := AxeToastState(soft)
    if (s3 = "unequipped" || s3 = "equipped")
        return s3
    return ""
}

PollAxeStateWindow(&lastText, checks := 5, stepMs := 85) {
    Loop checks {
        res := PollAxeToast(&lastText)
        if (res != "")
            return res
        if (A_Index < checks)
            Nap(stepMs)
    }
    return ""
}

EquipAxe() {
    axeKey := BaseKeyName(Cfg.keyAxe)
    if (axeKey = "")
        axeKey := "1"
    Note("Equipping axe (key " FormatKeyLabel(axeKey) ")...")
    lastText := ""
    ; Clear any lingering toast from a prior action before toggling
    pre := PollAxeToast(&lastText)
    if (pre = "equipped") {
        St.axeEquipped := true
        Note("Axe equipped confirmed.")
        return true
    }
    if (pre = "unequipped")
        Nap(250)

    Tap(axeKey)
    Nap(120)
    state := PollAxeStateWindow(&lastText, 5, 85)
    if (state = "equipped") {
        St.axeEquipped := true
        Note("Axe equipped confirmed.")
        return true
    }
    if (state = "unequipped") {
        if Cfg.trace
            LogLine("TRACE EquipAxe saw unequipped (press=1) [" StrReplace(lastText, "`n", " | ") "] - pressing " FormatKeyLabel(axeKey) " again")
        Nap(280)
        Tap(axeKey)
        Nap(140)
        state2 := PollAxeStateWindow(&lastText, 5, 85)
        if (state2 = "equipped") {
            St.axeEquipped := true
            Note("Axe equipped confirmed.")
            return true
        }
        if Cfg.trace
            LogLine("TRACE EquipAxe after unequip press=2 state=[" state2 "] last=[" StrReplace(lastText, "`n", " | ") "]")
        Note("WARNING: Axe was toggled back on after unequip, but OCR could not confirm the second toast.", 7000)
        return false
    }
    ; Never press axeKey a second time blindly when OCR returns "" — tapping again would unequip a newly equipped axe
    if Cfg.trace
        LogLine("TRACE EquipAxe unconfirmed after 1 press (skipping blind second toggle) last=[" StrReplace(lastText, "`n", " | ") "]")
    WarnNoAxe("Could not confirm axe equipped via OCR.")
    return false
}

ClassGuiTextMatch(text) {
    return RegExMatch(text, "i)c[l1]ass\s*chances|your\s*c[l1]asses|c[l1]ass\s*perks|auto\s*ro[l1]{2}|buy\s*ro[l1]{2}s|santa\s*bags|pick\s*a\s*c[l1]ass") > 0
}

ClassGuiOpen() {
    r := GameRect()
    scale := Min(3.0, Max(1.5, 1.5 * 1080 / r.h))
    leftTxt := ReadAreaSmooth(0.00, 0.19, 0.27, 0.12, scale).Text
    if ClassGuiTextMatch(leftTxt)
        return true
    rightTxt := ReadAreaSmooth(0.73, 0.19, 0.27, 0.26, scale).Text
    if ClassGuiTextMatch(rightTxt)
        return true
    botTxt := ReadAreaSmooth(0.25, 0.80, 0.50, 0.17, scale).Text
    return ClassGuiTextMatch(botTxt)
}

EnsureClassGuiClosed() {
    if !ClassGuiOpen()
        return false
    Note("Class GUI detected - closing it...")
    FocusGame()
    r := GameRect()
    ; red X close button in top-right corner of the Classes modal (measured from 133_wp_station)
    for pt in [[0.9646, 0.1319], [0.9625, 0.1350], [0.9670, 0.1300]] {
        ClickAt(r.x + r.w * pt[1], r.y + r.h * pt[2])
        Nap(150)
        if !ClassGuiOpen() {
            LogLine("Class GUI closed.")
            return true
        }
    }
    LogLine("WARNING: Class GUI still detected after close clicks.")
    return false
}

NoGiftsTextMatch(text) {
    return RegExMatch(text, "i)no\s*g[il1]fts?\s*[l1]eft|there\s*are\s*no\s*g[il1]fts?|come\s*back\s*[l1]ater|(?<![0-9])[0O]\s*G[il1]fts?\s*[l1]eft") > 0
}

NoGiftsLeft(toastOnly := false) {
    toastScale := Min(3, Max(2.0, 2.0 * 1080 / GameRect().h))
    toastText := ReadAreaSmooth(0.12, 0.72, 0.76, 0.18, toastScale).Text
    if NoGiftsTextMatch(toastText)
        return true
    if toastOnly
        return false
    scale := Min(3, Max(1.5, 1.5 * 1080 / GameRect().h))
    text := ReadAreaSmooth(0.0, 0.10, 1.0, 0.80, scale).Text
    if NoGiftsTextMatch(text)
        return true
    if (Cfg.trace && (InStr(toastText, "gift") || InStr(toastText, "later") || InStr(text, "Gift")))
        LogLine("TRACE NoGiftsLeft saw=[" StrReplace(toastText, "`n", " | ") "] [" StrReplace(text, "`n", " | ") "]")
    return false
}

; player list rows show large stat values such as "371SPG" or "130.16se"
TabListOpen() {
    text := ReadArea(0.20, 0.18, 0.60, 0.62, 1.5).Text
    if InStr(text, "House")    ; the delivery list also has numbers like these
        return false
    count := 0
    at := 1
    while (at := RegExMatch(text, "(?<![\w.,])\d[\d.,]*[A-Za-z]{2,6}(?!\w)", &m, at)) {
        count += 1
        at += m.Len
    }
    return count >= 2
}

CloseTabList() {
    if !TabListOpen()
        return
    Note("Player list is open - closing it with Tab...")
    FocusGame()
    Tap("Tab")
    Nap(300)
    if TabListOpen() {
        Tap("Tab")    ; nothing changed, so put it back the way it was
        Nap(150)
        LogLine("WARNING: Could not close the player list.")
    }
}

MenuOpenTextMatch(text) {
    return RegExMatch(text, "i)Te[l1]eport|Chr[il]stmas\s*Event") > 0
        || (RegExMatch(text, "i)\bSpawn\b") > 0 && RegExMatch(text, "i)\b(?:Event|Maps|Search)\b") > 0)
}

MenuOpen() {
    text := ReadArea(0.20, 0.18, 0.60, 0.62, 1.5).Text
    if MenuOpenTextMatch(text)
        return true
    text2 := ReadArea(0.24, 0.22, 0.52, 0.52, 2.0).Text
    if MenuOpenTextMatch(text2)
        return true
    if Cfg.trace
        LogLine("TRACE MenuOpen miss [" StrReplace(text, "`n", " | ") "] [" StrReplace(text2, "`n", " | ") "]")
    return false
}

ElfTutelTextMatch(text) {
    return RegExMatch(text, "i)e[l1]f\s*tut[eo]l|easy\s*quests|medium\s*quests|hard\s*quests|impossible\s*quests|your\s*upgrades") > 0
}

EnsureElfTutelClosed() {
    r := GameRect()
    scale := Min(3.0, Max(1.5, 1.5 * 1080 / r.h))
    txt := ReadAreaSmooth(0.22, 0.20, 0.56, 0.50, scale).Text
    if !ElfTutelTextMatch(txt)
        return false
    Note("Elf Tutel popup detected - closing it...")
    FocusGame()
    ; red X close button in top-right corner of Elf Tutel modal (measured from 638_wp_egg)
    for pt in [[0.7205, 0.2926], [0.7180, 0.2950], [0.7230, 0.2900]] {
        ClickAt(r.x + r.w * pt[1], r.y + r.h * pt[2])
        Nap(150)
        txt2 := ReadAreaSmooth(0.22, 0.20, 0.56, 0.50, scale).Text
        if !ElfTutelTextMatch(txt2) {
            LogLine("Elf Tutel popup closed.")
            return true
        }
    }
    LogLine("WARNING: Elf Tutel popup still detected after close clicks.")
    return false
}

EggPromptsVisible() {
    if !EnsureGdip()
        return false
    r := GameRect()
    if (r.w < 200 || r.h < 150)
        return false
    rx0 := Round(r.x + r.w * 0.22), ry0 := Round(r.y + r.h * 0.30)
    rw := Max(4, Round(r.w * 0.56)), rh := Max(4, Round(r.h * 0.48))
    hbm := OCR.CreateHBitmap(rx0, ry0, rw, rh, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return false
    rect := Buffer(16, 0), bmd := Buffer(A_PtrSize = 8 ? 32 : 24, 0)
    NumPut("int", 0, "int", 0, "int", rw, "int", rh, rect, 0)
    if DllCall("gdiplus\GdipBitmapLockBits", "ptr", pBmp, "ptr", rect, "uint", 1, "int", 0x26200A, "ptr", bmd) {
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
        return false
    }
    try {
        stride := NumGet(bmd, 8, "int")
        scan0 := NumGet(bmd, 16, "ptr")
        cols := (rw + 1) // 2
        gCol := Buffer(cols * 2, 0), yCol := Buffer(cols * 2, 0), pCol := Buffer(cols * 2, 0)
        minGap := Max(2, Round(r.w * 0.002)), maxGap := Max(10, Round(r.w * 0.030))
        minBoxW := Max(8, Round(r.w * 0.015)), maxBoxW := Max(14, Round(r.w * 0.045))
        y := 0
        while (y + 10 < rh) {
            c := 0
            while (c < cols) {
                x := c * 2, gHit := 0, yHit := 0, pHit := 0
                Loop 6 {
                    argb := NumGet(scan0 + (y + (A_Index - 1) * 2) * stride + x * 4, "uint")
                    rc := (argb >> 16) & 0xFF, gc := (argb >> 8) & 0xFF, bc := argb & 0xFF
                    if (gc >= 190 && rc >= 90 && rc <= 190 && bc <= 95)
                        gHit += 1
                    else if (rc >= 215 && gc >= 165 && gc <= 235 && bc <= 90)
                        yHit += 1
                    else if (bc >= 200 && rc >= 140 && rc <= 220 && gc <= 125)
                        pHit += 1
                }
                NumPut("ushort", gHit, gCol, c * 2)
                NumPut("ushort", yHit, yCol, c * 2)
                NumPut("ushort", pHit, pCol, c * 2)
                c += 1
            }
            c := 0
            while (c < cols) {
                if (NumGet(gCol, c * 2, "ushort") = 0) {
                    c += 1
                    continue
                }
                g0 := c * 2, g1 := g0, gSum := 0, cG := c
                while (cG < cols && cG * 2 - g0 <= maxBoxW) {
                    v := NumGet(gCol, cG * 2, "ushort")
                    if (v > 0)
                        gSum += v, g1 := cG * 2
                    cG += 1
                }
                if (gSum >= 12 && (g1 - g0) >= minBoxW) {
                    cY := (g1 + minGap + 1) // 2
                    y0 := -1, y1 := -1, ySum := 0
                    while (cY < cols && cY * 2 - g1 <= maxGap + maxBoxW) {
                        v := NumGet(yCol, cY * 2, "ushort")
                        if (v > 0) {
                            if (y0 < 0) {
                                if (cY * 2 - g1 <= maxGap)
                                    y0 := cY * 2, y1 := y0, ySum := v
                            } else if (cY * 2 - y0 <= maxBoxW) {
                                ySum += v, y1 := cY * 2
                            } else {
                                break
                            }
                        }
                        cY += 1
                    }
                    if (ySum >= 12 && (y1 - y0) >= minBoxW) {
                        cP := (y1 + minGap + 1) // 2
                        p0 := -1, p1 := -1, pSum := 0
                        while (cP < cols && cP * 2 - y1 <= maxGap + maxBoxW) {
                            v := NumGet(pCol, cP * 2, "ushort")
                            if (v > 0) {
                                if (p0 < 0) {
                                    if (cP * 2 - y1 <= maxGap)
                                        p0 := cP * 2, p1 := p0, pSum := v
                                } else if (cP * 2 - p0 <= maxBoxW) {
                                    pSum += v, p1 := cP * 2
                                } else {
                                    break
                                }
                            }
                            cP += 1
                        }
                        if (pSum >= 8 && (p1 - p0) >= minBoxW)
                            return true
                    }
                }
                c += 1
            }
            y += 4
        }
        return false
    } finally {
        DllCall("gdiplus\GdipBitmapUnlockBits", "ptr", pBmp, "ptr", bmd)
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
}

EggTextMatch(text) {
    return RegExMatch(text, "i)\bP[il1t]t[yv]\b") > 0
        || (RegExMatch(text, "i)\bOp[eo0]n\b") > 0 && RegExMatch(text, "i)\bA[uv]t[o0]\b") > 0)
        || RegExMatch(text, "i)\bA[uv]t[o0][\s\-]*Op[eo0]n\b|\b[138]\s*x\s*Op[eo0]n\b|\bTr[il1]p[l1]e\s*Hatch|\bA[uv]t[o0]\s*Hatch|\bEgg\s*Chances?\b") > 0
        || (RegExMatch(text, "i)\bA[uv]t[o0]\b") > 0 && RegExMatch(text, "i)\b(Event|Hatch)\b|\d+\s*[kKmMbB]\s*/\s*\d+") > 0)
}

EggVisible(logMiss := false) {
    if EggPromptsVisible()
        return true
    text := ReadArea(0.15, 0.02, 0.70, 0.90, 1.5).Text
    if EggTextMatch(text)
        return true
    text2 := ReadAreaSmooth(0.18, 0.20, 0.64, 0.64, Min(3.0, Max(1.8, 1.8 * 1080 / GameRect().h))).Text
    if EggTextMatch(text2)
        return true
    if (logMiss && Cfg.trace)
        LogLine("TRACE EggVisible miss [" StrReplace(text, "`n", " | ") "] [" StrReplace(text2, "`n", " | ") "]")
    return false
}

; ------------------------------------------------------------ route planning --

BuildNetwork() {
    n := {pts: [], edges: [], ids: Map(), names: Map(), houseNode: Map(), nodeToHouses: Map(), cache: Map()}
    for name, p in Data.nodes {
        n.pts.Push(p)
        n.ids[name] := n.pts.Length
        n.names[n.pts.Length] := name
    }
    for road in Data.roads {
        names := StrSplit(road, " ")
        Loop names.Length - 1
            n.edges.Push([n.ids[names[A_Index]], n.ids[names[A_Index + 1]]])
    }
    ; connect every house to the nearest point on any road
    for house, p in Data.houses {
        id := Attach(n, p, "house_" house)
        n.houseNode[house] := id
        if !n.nodeToHouses.Has(id)
            n.nodeToHouses[id] := []
        n.nodeToHouses[id].Push(house)
    }
    n.spawn := n.ids["spawn"]
    n.station := n.ids["station"]
    n.egg := n.ids["egg"]
    return n
}

NodeLabel(id) => Net.names.Has(id) ? Net.names[id] : ("pt_" id)

Attach(n, p, label := "") {
    best := 1.0e9, bi := 0, bx := 0, by := 0
    for i, e in n.edges {
        a := n.pts[e[1]], b := n.pts[e[2]]
        dx := b[1] - a[1], dy := b[2] - a[2]
        t := Max(0, Min(1, ((p[1] - a[1]) * dx + (p[2] - a[2]) * dy) / (dx * dx + dy * dy)))
        qx := a[1] + t * dx, qy := a[2] + t * dy
        d := Sqrt((p[1] - qx) ** 2 + (p[2] - qy) ** 2)
        if (d < best)
            best := d, bi := i, bx := qx, by := qy
    }
    a := n.edges[bi][1], b := n.edges[bi][2]
    for end in [a, b]
        if (Abs(n.pts[end][1] - bx) < 1 && Abs(n.pts[end][2] - by) < 1)
            return end
    n.pts.Push([bx, by])
    id := n.pts.Length
    if (label != "")
        n.names[id] := label
    n.edges[bi] := [a, id]
    n.edges.Push([id, b])
    return id
}

; Dijkstra from one node, cached
Tree(src) {
    if Net.cache.Has(src)
        return Net.cache[src]
    count := Net.pts.Length
    adj := [], dist := [], prev := [], done := []
    Loop count {
        adj.Push([])
        dist.Push(1.0e9)
        prev.Push(0)
        done.Push(false)
    }
    for e in Net.edges {
        a := Net.pts[e[1]], b := Net.pts[e[2]]
        d := Sqrt((a[1] - b[1]) ** 2 + (a[2] - b[2]) ** 2)
        adj[e[1]].Push([e[2], d])
        adj[e[2]].Push([e[1], d])
    }
    dist[src] := 0
    Loop count {
        u := 0, low := 1.0e9
        Loop count
            if (!done[A_Index] && dist[A_Index] < low)
                low := dist[A_Index], u := A_Index
        if !u
            break
        done[u] := true
        for link in adj[u]
            if (dist[u] + link[2] < dist[link[1]]) {
                dist[link[1]] := dist[u] + link[2]
                prev[link[1]] := u
            }
    }
    return Net.cache[src] := {dist: dist, prev: prev}
}

Dist(a, b) => Tree(a).dist[b]

PathTo(src, dst) {
    t := Tree(src)
    path := [dst]
    while (path[1] != src) {
        if !t.prev[path[1]]
            throw Error("No road between two points - check lib\data\MapData.ahk")
        path.InsertAt(1, t.prev[path[1]])
    }
    return path
}

; time-cost in map pixels: walk, or teleport and walk from spawn
Cost(a, b) => Min(Dist(a, b), Cfg.tpPx + Dist(Net.spawn, b))

; Shortest visiting order: exact Held-Karp up to 12 houses, multi-start CI/NN + 2-opt/Or-opt for 13..37
PlanOrder(start, list) {
    houses := []
    for house in list
        houses.Push(house)
    count := houses.Length
    if (count > 38)
        throw Error("The list was misread (too many houses).")
    if (count > 12)
        return PlanOrderHeuristic(start, houses)
    best := Map(), from := Map()
    full := (1 << count) - 1
    Loop count {
        i := A_Index
        best[((1 << (i - 1)) * 100) + i] := Cost(start, Net.houseNode[houses[i]])
    }
    Loop full {
        mask := A_Index
        Loop count {
            i := A_Index
            key := mask * 100 + i
            if !best.Has(key)
                continue
            Loop count {
                j := A_Index
                if (mask & (1 << (j - 1)))
                    continue
                next := (mask | (1 << (j - 1))) * 100 + j
                leg := Cost(Net.houseNode[houses[i]], Net.houseNode[houses[j]])
                c := best[key] + leg
                if (!best.Has(next) || c < best[next])
                    best[next] := c, from[next] := i
            }
        }
    }
    low := 1.0e9, last := 0
    Loop count {
        c := best[full * 100 + A_Index] + Cost(Net.houseNode[houses[A_Index]], Net.station)
        if (c < low)
            low := c, last := A_Index
    }
    order := [], mask := full
    while last {
        order.InsertAt(1, houses[last])
        key := mask * 100 + last
        mask &= ~(1 << (last - 1))
        last := from.Has(key) ? from[key] : 0
    }
    return order
}

RouteCost(start, order) {
    cur := start, tot := 0.0
    for h in order {
        nxt := Net.houseNode[h]
        tot += Cost(cur, nxt)
        cur := nxt
    }
    return tot + Cost(cur, Net.station)
}

; Fast asymmetric tour planner for 13..37 houses (Cheapest Insertion + Nearest Neighbor + 2-opt/Or-opt)
PlanOrderHeuristic(start, houses) {
    n := houses.Length
    if (n <= 1)
        return houses.Clone()
    bestOrd := SeedInsertionTour(start, houses)
    OptimizeTour(start, bestOrd)
    bestCost := RouteCost(start, bestOrd)
    seedLimit := (n <= 20) ? (n + 1) : 1
    Loop seedLimit {
        cand := SeedNearestTour(start, houses, A_Index - 1)
        OptimizeTour(start, cand)
        c := RouteCost(start, cand)
        if (c < bestCost)
            bestOrd := cand, bestCost := c
    }
    return bestOrd
}

SeedNearestTour(start, houses, firstIdx := 0) {
    rem := houses.Clone(), order := [], cur := start
    if (firstIdx > 0) {
        order.Push(rem[firstIdx])
        cur := Net.houseNode[rem[firstIdx]]
        rem.RemoveAt(firstIdx)
    }
    while rem.Length {
        bestIdx := 1, bestCost := 1.0e9
        Loop rem.Length {
            c := Cost(cur, Net.houseNode[rem[A_Index]])
            if (c < bestCost)
                bestCost := c, bestIdx := A_Index
        }
        order.Push(rem[bestIdx]), cur := Net.houseNode[rem[bestIdx]], rem.RemoveAt(bestIdx)
    }
    return order
}

SeedInsertionTour(start, houses) {
    rem := houses.Clone(), order := []
    while rem.Length {
        bestK := 1, bestPos := 1, bestDelta := 1.0e9
        for k, h in rem {
            nh := Net.houseNode[h]
            Loop order.Length + 1 {
                pos := A_Index
                a := (pos = 1) ? start : Net.houseNode[order[pos - 1]]
                b := (pos > order.Length) ? Net.station : Net.houseNode[order[pos]]
                d := Cost(a, nh) + Cost(nh, b) - Cost(a, b)
                if (d < bestDelta)
                    bestDelta := d, bestK := k, bestPos := pos
            }
        }
        order.InsertAt(bestPos, rem[bestK])
        rem.RemoveAt(bestK)
    }
    return order
}

OptimizeTour(start, order) {
    n := order.Length
    if (n <= 1)
        return
    improved := true
    while improved {
        improved := false
        Loop n - 1 {
            i := A_Index
            prevNode := (i = 1) ? start : Net.houseNode[order[i - 1]]
            nodeI := Net.houseNode[order[i]]
            fwdCost := Cost(prevNode, nodeI), revInner := 0
            j := i + 1
            while (j <= n) {
                nodePrev := Net.houseNode[order[j - 1]], nodeJ := Net.houseNode[order[j]]
                fwdCost += Cost(nodePrev, nodeJ)
                revInner += Cost(nodeJ, nodePrev)
                nextNode := (j = n) ? Net.station : Net.houseNode[order[j + 1]]
                if (Cost(prevNode, nodeJ) + revInner + Cost(nodeI, nextNode) + 1.0e-6 < fwdCost + Cost(nodeJ, nextNode)) {
                    l := i, r := j
                    while (l < r)
                        tmp := order[l], order[l] := order[r], order[r] := tmp, l += 1, r -= 1
                    improved := true
                    break 2
                }
                j += 1
            }
        }
        if improved
            continue
        for segLen in [1, 2, 3] {
            if (segLen >= n)
                continue
            i := 1
            while (i + segLen - 1 <= n) {
                j := i + segLen - 1
                a := (i = 1) ? start : Net.houseNode[order[i - 1]]
                b := (j = n) ? Net.station : Net.houseNode[order[j + 1]]
                hFirst := Net.houseNode[order[i]], hLast := Net.houseNode[order[j]]
                removeGain := Cost(a, hFirst) + Cost(hLast, b) - Cost(a, b)
                pos := 0
                while (pos <= n) {
                    if (pos >= i - 1 && pos <= j) {
                        pos += 1
                        continue
                    }
                    c := (pos = 0) ? start : Net.houseNode[order[pos]]
                    d := (pos = n) ? Net.station : Net.houseNode[order[pos + 1]]
                    addCost := Cost(c, hFirst) + Cost(hLast, d) - Cost(c, d)
                    if (addCost + 1.0e-6 < removeGain) {
                        seg := []
                        Loop segLen
                            seg.Push(order[i + A_Index - 1])
                        Loop segLen
                            order.RemoveAt(i)
                        ins := (pos > i) ? (pos - segLen + 1) : (pos + 1)
                        Loop segLen
                            order.InsertAt(ins + A_Index - 1, seg[A_Index])
                        improved := true
                        break 3
                    }
                    pos += 1
                }
                i += 1
            }
        }
    }
}

PopCount(x) {
    c := 0
    while x
        x &= x - 1, c++
    return c
}

JoinHouses(order) {
    s := ""
    for h in order
        s .= (s = "" ? "#" : " > #") h
    return s
}

; --------------------------------------------------------- tools / settings --

PreviewPlan() {
    list := ReadList()
    if !list.Count {
        Note("No delivery list found on screen.", 0)
        return
    }
    Note("Read " list.Count " houses. Order from station: " JoinHouses(PlanOrder(Net.station, list)), 0)
}

TreePopupTextMatch(text) {
    return RegExMatch(text, "i)\b(?:donate|contribute|decorate|ornament|add\s*gifts?|gifts?\s*left|rewards?\s*tier|tree\s*level|build\s*(?:the\s*)?christmas\s*tree)\b|tier\s*['\-]*\d+") > 0
}

TreePopupVisible() {
    scale := Min(3, Max(1.5, 1.5 * 1080 / GameRect().h))
    text := ReadArea(0.24, 0.22, 0.52, 0.50, scale).Text
    return TreePopupTextMatch(text)
}

EnsureTreePopupClosed() {
    if !TreePopupVisible()
        return false
    Note("Christmas Tree popup detected - closing it...")
    FocusGame()
    r := GameRect()
    ; red X close button in top-right corner of the Christmas Tree modal (measured from 003_tp_blocked_1)
    for pt in [[0.7552, 0.2757], [0.7520, 0.2780], [0.7580, 0.2730]] {
        ClickAt(r.x + r.w * pt[1], r.y + r.h * pt[2])
        Nap(150)
        if !TreePopupVisible() {
            LogLine("Christmas Tree popup closed.")
            return true
        }
    }
    LogLine("WARNING: Christmas Tree popup still detected after close clicks.")
    return false
}

BackOffFromTree() {
    EnsureTreePopupClosed()
    Hold(["s"])
    Nap(900)
    Hold([])
    Nap(150)
    EnsureTreePopupClosed()
    St.pos := 0
}

CheckTreeArrival(allowPopup := false, &dbg := "", baseL := 0, baseR := 0, &outL := 0, &outR := 0) {
    dbg := "", outL := 0, outR := 0
    if !EnsureGdip()
        return ""
    r := GameRect()
    bx0 := Round(r.x + r.w * 0.22), by0 := Round(r.y + r.h * 0.52)
    bw := Round(r.w * 0.56), bh := Round(r.h * 0.16)
    hbm := OCR.CreateHBitmap(bx0, by0, bw, bh, 0, 1)
    pBmp := 0
    if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm.ptr, "ptr", 0, "ptr*", &pBmp) || !pBmp)
        return ""
    leftYel := 0, rightYel := 0, road := 0
    step := Max(1, Round(r.w / 200))
    rect := Buffer(16, 0)
    NumPut("int", 0, "int", 0, "int", bw, "int", bh, rect)
    bmd := Buffer(32, 0)
    locked := false
    try {
        if DllCall("gdiplus\GdipBitmapLockBits", "ptr", pBmp, "ptr", rect, "uint", 1, "int", 0x26200A, "ptr", bmd)
            return ""
        locked := true
        stride := NumGet(bmd, 8, "int")
        scan0 := NumGet(bmd, 16, "ptr")
        ly0 := Round(bw * 0.107), ly1 := Round(bw * 0.375)
        ry0 := Round(bw * 0.625), ry1 := Round(bw * 0.893)
        rlEnd := Round(bw * 0.214), rrStart := Round(bw * 0.786)
        yelEndY := Round(bh * 0.875), roadStartY := Round(bh * 0.375)
        py := 0
        while (py < bh) {
            row := scan0 + py * stride
            px := 0
            while (px < bw) {
                off := row + px * 4
                bC := NumGet(off, 0, "uchar"), gC := NumGet(off, 1, "uchar"), rC := NumGet(off, 2, "uchar")
                if (py <= yelEndY && rC >= 205 && gC >= 180 && bC <= 115 && (rC - bC) >= 110) {
                    if (px >= ly0 && px <= ly1)
                        leftYel += 1
                    else if (px >= ry0 && px <= ry1)
                        rightYel += 1
                }
                if (py >= roadStartY && (px <= rlEnd || px >= rrStart)) {
                    if (rC >= 130 && rC <= 255 && gC >= 40 && gC <= 135 && bC >= 15 && bC <= 75 && rC >= gC + 60)
                        road += 1
                }
                px += step
            }
            py += step
        }
    } finally {
        if locked
            DllCall("gdiplus\GdipBitmapUnlockBits", "ptr", pBmp, "ptr", bmd)
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    }
    outL := leftYel, outR := rightYel
    dL := Max(0, leftYel - baseL), dR := Max(0, rightYel - baseR)
    dbg := Format("L={}({}) R={}({}) dL={} dR={} road={}", leftYel, baseL, rightYel, baseR, dL, dR, road)
    if ((dL >= 35 && dR >= 35) || (dL >= 120 && dR >= 25) || (dR >= 120 && dL >= 25))
        return "ring"
    if (allowPopup && road < 140 && TreePopupVisible())
        return "popup"
    return ""
}

MedianInt(arr) {
    n := arr.Length
    if (n = 0)
        return 0
    s := arr.Clone()
    Loop n - 1 {
        i := A_Index + 1
        key := s[i]
        j := i - 1
        while (j >= 1 && s[j] > key) {
            s[j + 1] := s[j]
            j -= 1
        }
        s[j + 1] := key
    }
    return s[(n + 1) // 2]
}

AutoCalibrateSpeed(force := false) {
    origSpeed := Cfg.speed
    maxAttempts := 3
    Loop maxAttempts {
        attempt := A_Index
        if (attempt > 1) {
            EnsureTreePopupClosed()
            Teleport()
        } else if (force || !St.pos || St.pos != Net.spawn) {
            EnsureTreePopupClosed()
            Teleport()
        }
        if (!St.axeEquipped)
            EquipAxe()
        Note("Auto-calibrating walk speed (walking to Christmas Tree ring)...", 0)
        t0 := ActiveMs()
        lastPopupChk := 0
        ringHits := 0
        tFirst := 0
        baseL := 0, baseR := 0, baseDone := false
        baseLSamples := [], baseRSamples := []
        lastDbg := ""
        popupChecks := 0
        hit := ""
        Hold(["w"])
        try {
            Loop {
                Nap(15)
                elapsed := ActiveMs() - t0
                if (elapsed > 12000)
                    break
                if (elapsed < 1200) {
                    ; sample held yellow accessories early on the road; median + cap avoids spike poisoning
                    if (elapsed >= 200 && elapsed <= 550) {
                        CheckTreeArrival(false, &lastDbg, 0, 0, &rawL, &rawR)
                        baseLSamples.Push(rawL)
                        baseRSamples.Push(rawR)
                    }
                    continue
                }
                if !baseDone {
                    baseL := Min(60, MedianInt(baseLSamples))
                    baseR := Min(60, MedianInt(baseRSamples))
                    baseDone := true
                }
                ; wait until 4.5s before OCR popup checks so OCR latency never stalls the ring timer on normal speeds
                allowPopup := (elapsed >= 4500 && elapsed - lastPopupChk >= 650)
                if allowPopup {
                    lastPopupChk := elapsed
                    popupChecks += 1
                }
                chk := CheckTreeArrival(allowPopup, &lastDbg, baseL, baseR, &curL, &curR)
                if (chk = "ring") {
                    if (ringHits = 0)
                        tFirst := elapsed
                    ringHits += 1
                    ; always require 2 consecutive hits so a single flashy frame cannot end calibration early
                    if (ringHits >= 2) {
                        hit := "ring"
                        break
                    }
                } else if (chk = "popup") {
                    hit := "popup"
                    break
                } else {
                    ringHits := 0
                    tFirst := 0
                }
            }
        } finally {
            Hold([])
        }
        secs := (ActiveMs() - t0) / 1000
        CaptureFrame("autocal_" (hit != "" ? hit : "timeout"))
        FlushFrames()
        if (hit = "") {
            St.pos := 0
            LogLine(Format("TRACE AutoCalibrate timeout after {:.2f}s - kept Speed={:.1f} ({}, popups={})", secs, origSpeed, lastDbg, popupChecks))
            Note(Format("Auto-calibration timed out; kept Speed={:.1f}", origSpeed), 6000)
            return false
        }
        ; give Roblox a moment after stopping so a late coast onto the tree ring reveals its GUI
        Nap(300)
        treeGui := (hit = "popup") || TreePopupVisible()
        if treeGui {
            LogLine(Format("TRACE AutoCalibrate triggered tree GUI (attempt={}/{}, secs={:.2f}, via={}, tFirst={}ms, {}, popups={}) - backing away and retrying", attempt, maxAttempts, secs, hit, tFirst, lastDbg, popupChecks))
            Note(Format("Tree GUI triggered during calibration ({}/{}) - walking back to retry...", attempt, maxAttempts), 3000)
            BackOffFromTree()
            if (attempt < maxAttempts)
                continue
            LogLine(Format("TRACE AutoCalibrate aborted after {} tree-GUI attempts - kept Speed={:.1f}", maxAttempts, origSpeed))
            Note(Format("Auto-calibration kept triggering the tree GUI; kept Speed={:.1f}", origSpeed), 6000)
            return false
        }
        measureSecs := (hit = "ring" && tFirst > 0) ? (tFirst / 1000) : secs
        speed := Round(145.5 / measureSecs, 1)   ; calibrated to match pre-autocal Speed=47.0 at the outer ring trigger line
        if (speed < 15 || speed > 90) {
            St.pos := 0
            LogLine(Format("TRACE AutoCalibrate rejected speed={:.1f} (meas={:.2f}s, stop={:.2f}s, hit={}, tFirst={}ms, {}, popups={})", speed, measureSecs, secs, hit, tFirst, lastDbg, popupChecks))
            Note(Format("Auto-calibration speed {:.1f} looked wrong; kept Speed={:.1f}", speed, origSpeed), 6000)
            return false
        }
        Cfg.speed := speed
        Cfg.tpPx := Cfg.tpSeconds * speed
        Cfg.calibrated := 1
        IniWrite speed, IniPath(), "walk", "Speed"
        IniWrite 1, IniPath(), "walk", "Calibrated"
        LogLine(Format("Auto-calibrated Speed={:.1f} (meas={:.2f}s, stop={:.2f}s, via={}, tFirst={}ms, {}, popups={})", speed, measureSecs, secs, hit, tFirst, lastDbg, popupChecks))
        Note(Format("Auto-calibrated Speed={:.1f} ({:.2f}s via {})", speed, measureSecs, hit), 5000)
        St.pos := 0
        Teleport()
        return true
    }
    return false
}

CalibrateSpeed() {
    calKey := BaseKeyName(Cfg.keyCalibrate)
    calLbl := FormatKeyLabel(Cfg.keyCalibrate)
    Teleport()
    Note("Release " calLbl ", then press " calLbl " again to START walking.", 0)
    KeyWait calKey
    KeyWait calKey, "D"
    KeyWait calKey
    Note("Walking. Press " calLbl " the moment you step onto the big tree's platform.", 0)
    t0 := NowMs()
    Hold(["w"])
    while !GetKeyState(calKey, "P") {
        Nap(5)
        if (NowMs() - t0 > 15000)
            throw Error("Calibration timed out.")
    }
    secs := (NowMs() - t0) / 1000
    Hold([])
    speed := Round(150 / secs, 1)     ; spawn to platform edge (~150 map px)
    if (speed < 15 || speed > 90)
        throw Error("Measured speed " speed " looks wrong, so nothing was saved.")
    Cfg.speed := speed
    Cfg.tpPx := Cfg.tpSeconds * speed
    Cfg.calibrated := 1
    IniWrite speed, IniPath(), "walk", "Speed"
    IniWrite 1, IniPath(), "walk", "Calibrated"
    Note("Saved Speed=" speed, 0)
}

SaveTeleportButton() {
    if !PdIsGameActive() {
        Note("Click into Roblox, hover the Teleport button, then press " FormatKeyLabel(Cfg.keySaveTp) ".")
        return
    }
    hwnd := PdFindGameHwnd()
    if !hwnd
        return
    CoordMode "Mouse", "Screen"
    MouseGetPos &mx, &my
    WinGetClientPos &x, &y, &w, &h, "ahk_id " hwnd
    Cfg.tpX := Round((mx - x) / w, 4), Cfg.tpY := Round((my - y) / h, 4)
    IniWrite Cfg.tpX, IniPath(), "teleport", "ButtonX"
    IniWrite Cfg.tpY, IniPath(), "teleport", "ButtonY"
    Note("Teleport button saved: " Cfg.tpX ", " Cfg.tpY)
}

IniPath() => A_ScriptDir "\lib\config\settings.ini"
LogPath() => A_ScriptDir "\lib\logs\delivery_log.txt"
DebugFramesDir() => A_ScriptDir "\lib\logs\debug_frames"

EnsureDir(dir) {
    if !DirExist(dir)
        DirCreate dir
}

NormalizeIdleMode(mode) {
    s := StrLower(Trim(String(mode)))
    if (s = "snow")
        return "snow"
    if (s = "egg_minigame" || InStr(s, "mini"))
        return "egg_minigame"
    return "egg"
}

LoadSettings() {
    defaults := [
        ["game", "window", "Window", "ahk_exe RobloxPlayerBeta.exe"],
        ["game", "windowW", "WindowW", 1024],
        ["game", "windowH", "WindowH", 768],
        ["idle", "idleMode", "Mode", "egg"],
        ["idle", "snowStockings", "SnowStockings", 1],
        ["idle", "snowBtnX", "SnowBtnX", 0.6050],
        ["idle", "snowBtnY", "SnowBtnY", 0.4320],
        ["idle", "eggBtnX", "EggBtnX", 0.6635],
        ["idle", "eggBtnY", "EggBtnY", 0.4320],
        ["idle", "minigameSouth", "MinigameSouth", 92],
        ["idle", "minigameEast", "MinigameEast", 44],
        ["idle", "snowWalkRightMs", "SnowWalkRightMs", 1100],
        ["idle", "autoCollectX", "AutoCollectBtnX", 0.0448],
        ["idle", "autoCollectY", "AutoCollectBtnY", 0.2412],
        ["walk", "speed", "Speed", 38],
        ["walk", "stationWalk", "StationWalk", "w:7900,a:2600,wa:350"],
        ["walk", "eggWalk", "EggWalk", "w:6500,a:2000,w:600"],
        ["walk", "leaveKey", "LeaveKey", "s"],
        ["walk", "leaveMs", "LeaveMs", 1800],
        ["walk", "stopShort", "StopShort", 4],
        ["walk", "resetEvery", "ResetEvery", 2],
        ["walk", "autoCalibrate", "AutoCalibrate", 1],
        ["walk", "calibrated", "Calibrated", 0],
        ["camera", "turnKey", "TurnKey", "Right"],
        ["camera", "turnMs", "TurnMs", 770],
        ["camera", "zoomNotches", "ZoomNotches", 6],
        ["teleport", "tpX", "ButtonX", 0.6020],
        ["teleport", "tpY", "ButtonY", 0.4679],
        ["teleport", "loadMs", "LoadMs", 3000],
        ["teleport", "tpSeconds", "TpSeconds", 14],
        ["debug", "trace", "Trace", 0],
        ["debug", "traceOcrFail", "TraceOcrFail", 0],
        ["keybinds", "keyStart", "StartKey", "F1"],
        ["keybinds", "keyStop", "StopKey", "F2"],
        ["keybinds", "keyClose", "CloseKey", "F3"],
        ["keybinds", "keyCalibrate", "CalibrateKey", "F4"],
        ["keybinds", "keyReload", "ReloadKey", "F5"],
        ["keybinds", "keySaveTp", "SaveTpKey", "F6"],
        ["keybinds", "keyPause", "PauseKey", "F8"],
        ["keybinds", "keyAxe", "AxeKey", "1"]
        ]
    c := {}
    EnsureDir(A_ScriptDir "\lib\config")
    path := IniPath()
    for d in defaults {
        value := IniRead(path, d[1], d[3], "?")
        if (value = "?") {
            value := d[4]
            IniWrite value, path, d[1], d[3]
        }
        c.%d[2]% := IsNumber(value) ? Number(value) : value
    }
    c.idleMode := NormalizeIdleMode(c.idleMode)
    ReconnectAccounts.MigrateLegacy()
    c.tpPx := c.tpSeconds * c.speed
    return c
}

Note(msg, ms := 4000) {
    ToolTip msg, 10, 10
    LogLine(msg)
    static clear := () => ToolTip()
    SetTimer clear, 0
    if ms
        SetTimer clear, -ms
}

ResetCalibration() {
    if St.busy {
        Note("Stop the run (" FormatKeyLabel(Cfg.keyStop) ") before resetting calibration.")
        return
    }
    Cfg.calibrated := 0
    IniWrite 0, IniPath(), "walk", "Calibrated"
    Note("Calibration reset. Next " FormatKeyLabel(Cfg.keyStart) " run will auto-calibrate.")
}

; ---------------------------------------------- SessionGuard.ahk IPC bridge --

ReadGuardSignalSeq() {
    path := ScriptRunner.GuardSignalPath
    if !FileExist(path)
        return 0
    try return Integer(IniRead(path, "signal", "Seq", "0"))
    return 0
}

CheckSessionGuardSignal() {
    St.lastDiscCheck := NowMs()
    path := ScriptRunner.GuardSignalPath
    if !FileExist(path)
        return
    seq := ReadGuardSignalSeq()
    if (seq <= St.lastSignalSeq)
        return
    sigType := ""
    sigMsg := ""
    try {
        sigType := IniRead(path, "signal", "Type", "")
        sigMsg := IniRead(path, "signal", "Msg", "")
    }
    if (sigType = "rejoining") {
        ReleaseAll()
        LogLine("Waiting for Session Guard: " (sigMsg != "" ? sigMsg : "rejoining VIP server..."))
        tEnd := NowMs() + 90000
        while (NowMs() < tEnd) {
            if St.stop
                throw StopRun("stop")
            if !ScriptRunner.IsRunning("session_guard")
                break
            curSeq := ReadGuardSignalSeq()
            if (curSeq > seq) {
                St.lastSignalSeq := curSeq - 1
                CheckSessionGuardSignal()
                return
            }
            Sleep 250
        }
        St.lastSignalSeq := seq
        return
    }
    St.lastSignalSeq := seq
    if (sigType = "reconnected") {
        St.pos := 0
        St.zoomed := false
        St.axeEquipped := false
        LogLine("Session Guard rejoined VIP server - restarting delivery cycle.")
        throw ReconnectedRun("reconnected")
    }
    if (sigType = "stopped") {
        St.stop := true
        St.paused := false
        Note("Stopped by Session Guard (" (sigMsg != "" ? sigMsg : "error 276") ").", 0)
        throw StopRun("session guard stop")
    }
    if (sigType = "paused") {
        St.paused := true
        UpdateGuiStatus("paused")
        LogLine("Paused by Session Guard: " (sigMsg != "" ? sigMsg : "rejoin failed."))
        CheckPaused()
    }
}

ResetLog() {
    try {
        EnsureDir(A_ScriptDir "\lib\logs")
        f := FileOpen(LogPath(), "w")
        if f
            f.Close()
    }
    GuiClearLog()
}

LogLine(msg) {
    ts := FormatTime(, "HH:mm:ss")
    line := ts "  " msg "`n"
    EnsureDir(A_ScriptDir "\lib\logs")
    path := LogPath()
    Loop 4 {
        try {
            FileAppend line, path
            break
        } catch {
            Sleep 10
        }
    }
    GuiAppendLog(ts, msg)
}

CaptureFrame(label) {
    if !Cfg.trace
        return
    try {
        r := GameRect()
        if (r.w < 40 || r.h < 40)
            return
        hbm := OCR.CreateHBitmap(r.x, r.y, r.w, r.h, 0, 0.6)
        St.frames.Push({label: label, hbm: hbm, ms: Round(NowMs() - St.runT0)})
    }
}

FlushFrames() {
    if !St.frames.Length
        return
    dir := DebugFramesDir()
    if !St.dirReset {
        DirCreate dir
        try FileDelete dir "\*.png"
        St.dirReset := true
    }
    for f in St.frames {
        St.frameSeq += 1
        safe := RegExReplace(f.label, "[^A-Za-z0-9_-]", "_")
        path := Format("{1}\{2:03d}_{3}_{4}ms.png", dir, St.frameSeq, safe, f.ms)
        SaveHBitmapPng(f.hbm, path)
    }
    St.frames := []
}

FormatHouseList(list) {
    if !(list is Map) || !list.Count
        return "(none)"
    out := ""
    for k, v in list
        out .= (out != "" ? ", " : "") "#" k (v > 1 ? " (x" v ")" : "")
    return out
}

PruneFailedOcrDirs(maxAgeHours := 8) {
    base := DebugFramesDir()
    if !DirExist(base)
        return
    maxAgeSecs := maxAgeHours * 3600
    Loop Files, base "\failed_ocr_*", "D" {
        try {
            if RegExMatch(A_LoopFileName, "^failed_ocr_(\d{4})-(\d{2})-(\d{2})_(\d{2})-(\d{2})-(\d{2})", &m)
                ts := m[1] m[2] m[3] m[4] m[5] m[6]
            else
                ts := A_LoopFileTimeModified
            if (DateDiff(A_Now, ts, "Seconds") >= maxAgeSecs)
                DirDelete A_LoopFileFullPath, true
        }
    }
}

SaveFailedOcr(reason, thoughtHouses := "", rawTrace := "", force := false) {
    if (!force && !Cfg.traceOcrFail)
        return
    PruneFailedOcrDirs()
    try {
        r := GameRect()
        if (r.w < 40 || r.h < 40)
            return
        stamp := FormatTime(, "yyyy-MM-dd_HH-mm-ss")
        base := DebugFramesDir()
        EnsureDir(base)
        dir := base "\failed_ocr_" stamp
        while DirExist(dir) {
            St.ocrFailSeq += 1
            dir := base "\failed_ocr_" stamp "_" St.ocrFailSeq
        }
        DirCreate dir
        hbm := OCR.CreateHBitmap(Round(r.x + r.w * 0.855), Round(r.y + r.h * 0.145), Round(r.w * 0.145), Round(r.h * 0.295), 0, 1)
        SaveHBitmapPng(hbm, dir "\delivery_list.png")
        logText := "Time: " FormatTime(, "yyyy-MM-dd HH:mm:ss") "`r`n"
        logText .= "Reason: " reason "`r`n"
        logText .= "OCR thought: " (thoughtHouses != "" ? thoughtHouses : "(none)") "`r`n"
        logText .= "Last list read: " (St.lastListHouses != "" ? St.lastListHouses : "(none)") "`r`n"
        if (rawTrace != "")
            logText .= "Raw OCR:" rawTrace "`r`n"
        f := FileOpen(dir "\ocr_info.txt", "w", "UTF-8-RAW")
        if f {
            f.Write(logText)
            f.Close()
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