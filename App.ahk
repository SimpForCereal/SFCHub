#Requires AutoHotkey v2.0
#SingleInstance Force
;@Ahk2Exe-SetName SFC ScriptHub
;@Ahk2Exe-SetDescription Macroes made for Roblox RCU
;@Ahk2Exe-SetVersion 1.0.0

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

#Include %A_ScriptDir%\lib\ocr\OCR.ahk
#Include %A_ScriptDir%\lib\data\MapData.ahk
#Include %A_ScriptDir%\lib\ui\Gui.ahk
#Include %A_ScriptDir%\lib\scripts\PresentDelivery.ahk
#Include %A_ScriptDir%\lib\account\SecureAccount.ahk
#Include %A_ScriptDir%\lib\webhook\Webhook.ahk
#Include %A_ScriptDir%\lib\updater\Updater.ahk

global APP_VERSION := "1.0"

global Cfg := {}
global Data := {}
global Net := {}
global St := {}
global Ui := {win: 0, logCtrl: 0, logHwnd: 0, statusDot: 0, statusText: 0, bindBtns: Map(), actionBtns: Map(), calHint: 0, vipText: 0, btn276: 0, btnOcrFail: 0, navItems: Map(), pagePd: [], pageFuture: [], activeMacro: "present_delivery", capturing: false, hotkeySpecs: []}

OnExit((*) => ReleaseAll())
PD_Init()
InitGui()
ApplyKeybinds()
Note("Ready. " FormatKeyLabel(Cfg.keyStart) " = start, " FormatKeyLabel(Cfg.keyStop) " = stop")
SetTimer(() => Updater.Check(false), -1500)
F9::Webhook.Event("Warn", "Debug", "manual real-path test", 0xFAA61A, true, 0)
