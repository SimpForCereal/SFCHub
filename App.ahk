#Requires AutoHotkey v2.0
#SingleInstance Force
;@Ahk2Exe-SetName SFC ScriptHub
;@Ahk2Exe-SetDescription Macroes made for Roblox RCU
;@Ahk2Exe-SetVersion 1.1.12

if !A_IsAdmin {
    try Run '*RunAs "' (A_IsCompiled ? A_ScriptFullPath : A_AhkPath '" /restart "' A_ScriptFullPath) '"'
    ExitApp()
}

SendMode "Event"
InstallKeybdHook()
SetKeyDelay -1, -1
SetMouseDelay 10
CoordMode "Mouse", "Screen"
DllCall("SetThreadDpiAwarenessContext", "ptr", -4, "ptr")
DllCall("Winmm\timeBeginPeriod", "UInt", 1)

#Include %A_ScriptDir%\lib\core\ScriptRunner.ahk
#Include %A_ScriptDir%\lib\ocr\OCR.ahk
#Include %A_ScriptDir%\lib\data\MapData.ahk
#Include %A_ScriptDir%\lib\ui\Gui.ahk
#Include %A_ScriptDir%\lib\scripts\PresentDelivery.ahk
#Include %A_ScriptDir%\lib\account\SecureAccount.ahk
#Include %A_ScriptDir%\lib\webhook\Webhook.ahk
#Include %A_ScriptDir%\lib\updater\Updater.ahk

global APP_VERSION := "1.1.12"

global Cfg := {}
global Data := {}
global Net := {}
global St := {}
global Ui := {win: 0, logCtrl: 0, logHwnd: 0, recLogHwnd: 0, bakLogHwnd: 0, stkLogHwnd: 0, statusDot: 0, statusText: 0, recStatusDot: 0, recStatusText: 0, bakStatusDot: 0, bakStatusText: 0, stkStatusDot: 0, stkStatusText: 0, recKeepAliveInfo: 0, bakStatsText: 0, bakMinValEdit: 0, bakMinDevEdit: 0, bakBtnVip: 0, bakBtnDev: 0, bakBtnSeller: 0, bakBtnReset: 0, bakCoinText: 0, bakLogOffset: 0, bakPickingCoin: false, bakBindBtns: Map(), bakActionBtns: Map(), bakKeys: 0, stkStatsText: 0, stkRetryEdit: 0, stkBtnLoop: 0, stkBtnOpenAll: 0, stkBtnTrace: 0, stkLogOffset: 0, stkBindBtns: Map(), stkActionBtns: Map(), stkKeys: 0, pdIdleDdl: 0, bindBtns: Map(), actionBtns: Map(), calHint: 0, btnOcrFail: 0, navItems: Map(), pagePd: [], pageBakery: [], pageStockings: [], pageReconnect: [], pageFuture: [], activeMacro: "present_delivery", capturing: false, hotkeySpecs: [], recLv: 0, recSelId: "", recBtnEnabled: 0, recBtn276: 0, recBtnPd: 0, recSelLabel: 0, recLogOffset: 0, recPicking: false, pendingLaunch: 0}

OnExit((*) => (SaveUiState(), ReleaseAll(), ScriptRunner.StopAll()))
PD_Init()
InitGui()
ApplyKeybinds()
Note("Ready. " FormatKeyLabel(Cfg.keyStart) " = start, " FormatKeyLabel(Cfg.keyStop) " = stop")
SetTimer(() => Updater.Check(false), -1500)
F9::Webhook.Event("Warn", "Debug", "manual real-path test", 0xFAA61A, true, 0)
