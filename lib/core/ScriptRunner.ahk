; ============================================================================
;  ScriptRunner.ahk - launches and manages multiple standalone AHK scripts
;  simultaneously alongside the main Hub GUI, plus shared IPC coordination
;  (busy locks, next-action scheduling, keep-alive requests, and signals).
; ============================================================================

class ScriptRunner {
    static procs := Map()

    static IpcDir => EnvGet("LOCALAPPDATA") "\PresentDelivery\ipc"
    static GuardStatePath => this.IpcDir "\session_guard_state.ini"
    static GuardSignalPath => this.IpcDir "\pd_signal.ini"
    static GuardStopFlag => this.IpcDir "\session_guard_stop.flag"
    static KeepAliveFlag => this.IpcDir "\keepalive_now.flag"
    static ActivityPath => this.IpcDir "\activity.ini"
    static GuardLogPath => A_ScriptDir "\lib\logs\session_guard_log.txt"
    static BakeryStatePath => this.IpcDir "\bakery_state.ini"
    static BakeryStopFlag => this.IpcDir "\bakery_stop.flag"
    static BakeryPauseFlag => this.IpcDir "\bakery_pause.flag"
    static BakeryLogPath => A_ScriptDir "\lib\logs\bakery_log.txt"
    static StockingsStatePath => this.IpcDir "\stockings_state.ini"
    static StockingsStopFlag => this.IpcDir "\stockings_stop.flag"
    static StockingsPauseFlag => this.IpcDir "\stockings_pause.flag"
    static StockingsLogPath => A_ScriptDir "\lib\logs\stockings_log.txt"

    static StopFlagFor(id) => this.IpcDir "\" id "_stop.flag"

    static NowUtc() {
        return DateDiff(A_NowUTC, "19700101000000", "Seconds")
    }

    static EnsureIpc() {
        if !DirExist(this.IpcDir)
            DirCreate this.IpcDir
    }

    ; ---------- process management ----------

    static IsRunning(id) {
        if this.procs.Has(id) {
            pid := this.procs[id].pid
            if (pid && ProcessExist(pid))
                return true
            this.procs.Delete(id)
        }
        if (id = "session_guard" && FileExist(this.GuardStatePath)) {
            try {
                pid := Integer(IniRead(this.GuardStatePath, "status", "Pid", "0"))
                running := IniRead(this.GuardStatePath, "status", "Running", "0")
                if (running = "1" && pid && ProcessExist(pid)) {
                    this.procs[id] := {pid: pid, script: ""}
                    return true
                }
            }
        }
        if (id = "bakery" && FileExist(this.BakeryStatePath)) {
            try {
                pid := Integer(IniRead(this.BakeryStatePath, "status", "Pid", "0"))
                running := IniRead(this.BakeryStatePath, "status", "Running", "0")
                if (running = "1" && pid && ProcessExist(pid)) {
                    this.procs[id] := {pid: pid, script: ""}
                    return true
                }
            }
        }
        if (id = "stockings" && FileExist(this.StockingsStatePath)) {
            try {
                pid := Integer(IniRead(this.StockingsStatePath, "status", "Pid", "0"))
                running := IniRead(this.StockingsStatePath, "status", "Running", "0")
                if (running = "1" && pid && ProcessExist(pid)) {
                    this.procs[id] := {pid: pid, script: ""}
                    return true
                }
            }
        }
        return false
    }

    static GetPid(id) {
        return this.IsRunning(id) ? this.procs[id].pid : 0
    }

    static RunningCount() {
        count := 0
        ids := []
        for id in this.procs
            ids.Push(id)
        for id in ids {
            if this.IsRunning(id)
                count += 1
        }
        return count
    }

    static Start(id, scriptPath, extraArgs := "") {
        if this.IsRunning(id)
            return true
        if !FileExist(scriptPath) {
            LogLine("ERROR: Cannot start '" id "' — file not found: " scriptPath)
            return false
        }
        if A_IsCompiled {
            LogLine("ERROR: Running separate .ahk scripts requires AutoHotkey v2 (uncompiled mode).")
            return false
        }
        this.EnsureIpc()
        flag := this.StopFlagFor(id)
        try if FileExist(flag)
            FileDelete flag

        cmd := '"' A_AhkPath '" "' scriptPath '"' (extraArgs != "" ? " " extraArgs : "")
        try {
            Run cmd, , , &pid
            this.procs[id] := {pid: pid, script: scriptPath}
            LogLine("Started script '" id "' (PID " pid ").")
            return true
        } catch Error as e {
            LogLine("ERROR: Failed to start '" id "': " e.Message)
            return false
        }
    }

    static Stop(id, timeoutMs := 1800) {
        if !this.IsRunning(id)
            return true
        pid := this.procs[id].pid
        this.EnsureIpc()
        flag := this.StopFlagFor(id)
        try {
            f := FileOpen(flag, "w")
            if f {
                f.Write("stop")
                f.Close()
            }
        }
        tEnd := A_TickCount + timeoutMs
        while (A_TickCount < tEnd && ProcessExist(pid))
            Sleep 50
        if ProcessExist(pid) {
            try ProcessClose pid
            tEnd2 := A_TickCount + 800
            while (A_TickCount < tEnd2 && ProcessExist(pid))
                Sleep 50
        }
        try if FileExist(flag)
            FileDelete flag
        if this.procs.Has(id)
            this.procs.Delete(id)
        LogLine("Stopped script '" id "'.")
        return !ProcessExist(pid)
    }

    static StopAll() {
        ids := []
        for id in this.procs
            ids.Push(id)
        for id in ids
            this.Stop(id, 1200)
        if this.IsRunning("session_guard")
            this.Stop("session_guard", 1200)
    }

    ; ---------- generic macro busy / schedule coordination ----------
    ; Any current or future script calls SetScriptBusy(id, true) before sending
    ; inputs, and SetScriptBusy(id, false, nextRunUtc) when idle (e.g. hatching).

    static SetScriptBusy(id, isBusy, nextActionUtc := 0) {
        this.EnsureIpc()
        try {
            IniWrite (isBusy ? 1 : 0), this.ActivityPath, "busy", id
            IniWrite ProcessExist(), this.ActivityPath, "pids", id
            IniWrite this.NowUtc(), this.ActivityPath, "updated", id
            if (nextActionUtc > 0)
                IniWrite nextActionUtc, this.ActivityPath, "next_action", id
            else
                try IniDelete this.ActivityPath, "next_action", id
        }
    }

    static ClearScriptState(id) {
        if !FileExist(this.ActivityPath)
            return
        try IniDelete this.ActivityPath, "busy", id
        try IniDelete this.ActivityPath, "pids", id
        try IniDelete this.ActivityPath, "updated", id
        try IniDelete this.ActivityPath, "next_action", id
    }

    ; Returns true when a Bakery script is actively running but sitting safely in passive
    ; counter wait ("waiting_dev" or "waiting_vip") where keep-alive jumps are always safe.
    static IsScriptPassivelyWaiting(id) {
        stateFile := ""
        if (id = "bakery")
            stateFile := this.BakeryStatePath
        if (stateFile = "" || !FileExist(stateFile))
            return false
        try {
            running := IniRead(stateFile, "status", "Running", "0")
            if (running != "1")
                return false
            pid := Integer(IniRead(stateFile, "status", "Pid", "0"))
            if (pid && !ProcessExist(pid))
                return false
            phase := StrLower(Trim(IniRead(stateFile, "status", "Phase", "")))
            return (phase = "waiting_dev" || phase = "waiting_vip" || phase = "paused" || phase = "guard_wait")
        }
        return false
    }

    static ActiveBusyMacroIds(excludeId := "") {
        ids := []
        if !FileExist(this.ActivityPath)
            return ids
        section := ""
        try section := IniRead(this.ActivityPath, "busy")
        if (section = "")
            return ids
        for line in StrSplit(StrReplace(section, "`r`n", "`n"), "`n") {
            if !RegExMatch(line, "^([^=]+)=(.*)$", &m)
                continue
            id := Trim(m[1])
            val := Trim(m[2])
            if (id = "" || id = excludeId || val = "0")
                continue
            pid := 0
            try pid := Integer(IniRead(this.ActivityPath, "pids", id, "0"))
            if (pid && !ProcessExist(pid)) {
                this.ClearScriptState(id)
                continue
            }
            if this.IsScriptPassivelyWaiting(id) {
                try IniWrite 0, this.ActivityPath, "busy", id
                continue
            }
            ids.Push(id)
        }
        return ids
    }

    static AreMacrosBusy(excludeId := "") {
        return this.ActiveBusyMacroIds(excludeId).Length > 0
    }

    static SecondsUntilNextAction(excludeId := "") {
        if !FileExist(this.ActivityPath)
            return -1
        section := ""
        try section := IniRead(this.ActivityPath, "next_action")
        if (section = "")
            return -1
        now := this.NowUtc()
        best := -1
        for line in StrSplit(StrReplace(section, "`r`n", "`n"), "`n") {
            if !RegExMatch(line, "^([^=]+)=(.*)$", &m)
                continue
            id := Trim(m[1])
            if (id = "" || id = excludeId)
                continue
            pid := 0
            try pid := Integer(IniRead(this.ActivityPath, "pids", id, "0"))
            if (pid && !ProcessExist(pid)) {
                this.ClearScriptState(id)
                continue
            }
            target := 0
            try target := Integer(Trim(m[2]))
            if (target <= 0)
                continue
            rem := target - now
            if (rem > 0 && (best < 0 || rem < best))
                best := rem
        }
        return best
    }

    ; ---------- SessionGuard coordination helpers ----------

    static IsGuardActive() {
        if !this.IsRunning("session_guard")
            return false
        try return IniRead(this.GuardStatePath, "status", "Active", "0") = "1"
        return false
    }

    static IsGuardDeferred() {
        if !this.IsRunning("session_guard")
            return false
        try return IniRead(this.GuardStatePath, "status", "Phase", "idle") = "deferred"
        return false
    }

    static LastKeepAliveUtc() {
        if !FileExist(this.GuardStatePath)
            return 0
        try return Integer(IniRead(this.GuardStatePath, "status", "LastKeepAlive", "0"))
        return 0
    }

    static NextKeepAliveUtc() {
        if !FileExist(this.GuardStatePath)
            return 0
        try return Integer(IniRead(this.GuardStatePath, "status", "NextKeepAlive", "0"))
        return 0
    }

    static RequestKeepAlive() {
        this.EnsureIpc()
        try {
            f := FileOpen(this.KeepAliveFlag, "w")
            if f {
                f.Write(String(this.NowUtc()))
                f.Close()
            }
        }
    }

    static WaitForGuard(timeoutMs := 60000, stopCheckFn := 0) {
        if !this.IsGuardActive()
            return true
        tEnd := A_TickCount + timeoutMs
        while (A_TickCount < tEnd) {
            if (IsObject(stopCheckFn) && stopCheckFn())
                return false
            if !this.IsGuardActive()
                return true
            Sleep 200
        }
        return !this.IsGuardActive()
    }

    ; ---------- Roblox / VR client window helpers ----------

    static IsRobloxExeName(procName) {
        p := StrLower(Trim(String(procName)))
        return (RegExMatch(p, "^robloxplayer[a-z0-9_-]*\.exe$") > 0) && !RegExMatch(p, "(?:launcher|installer|crash)")
    }

    static IsRobloxProcessHwnd(hwnd) {
        if (!hwnd || !WinExist("ahk_id " hwnd))
            return false
        try return this.IsRobloxExeName(WinGetProcessName("ahk_id " hwnd))
        return false
    }

    static ListRobloxHwnds() {
        out := []
        seen := Map()
        for criteria in ["ahk_class WINDOWSCLIENT", "ahk_exe RobloxPlayerBeta.exe", "ahk_exe RobloxPlayerBetaVR.exe", "ahk_exe RobloxPlayerVR.exe"] {
            try {
                for hwnd in WinGetList(criteria) {
                    if seen.Has(hwnd)
                        continue
                    if (criteria = "ahk_exe RobloxPlayerBeta.exe" || this.IsRobloxProcessHwnd(hwnd)) {
                        seen[hwnd] := true
                        out.Push(hwnd)
                    }
                }
            }
        }
        if (out.Length = 0) {
            try {
                for hwnd in WinGetList() {
                    if (!seen.Has(hwnd) && this.IsRobloxProcessHwnd(hwnd)) {
                        seen[hwnd] := true
                        out.Push(hwnd)
                    }
                }
            }
        }
        return out
    }

    static FindRobloxWindow(winSpec := "ahk_exe RobloxPlayerBeta.exe") {
        s := Trim(String(winSpec))
        if (s != "" && s != "ahk_exe RobloxPlayerBeta.exe") {
            try {
                if (hwnd := WinExist(s))
                    return hwnd
            }
        }
        try {
            activeHwnd := WinActive("A")
            if (activeHwnd && this.IsRobloxProcessHwnd(activeHwnd))
                return activeHwnd
        }
        try {
            if (hwnd := WinExist("ahk_exe RobloxPlayerBeta.exe"))
                return hwnd
        }
        for hwnd in this.ListRobloxHwnds()
            return hwnd
        return 0
    }

    static IsRobloxWindowActive(winSpec := "ahk_exe RobloxPlayerBeta.exe") {
        activeHwnd := 0
        try activeHwnd := WinActive("A")
        if !activeHwnd
            return false
        s := Trim(String(winSpec))
        if (s != "" && s != "ahk_exe RobloxPlayerBeta.exe") {
            try return WinActive(s) = activeHwnd
        }
        return this.IsRobloxProcessHwnd(activeHwnd)
    }
}
