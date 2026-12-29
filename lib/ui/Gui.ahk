; ============================================================================
;  Monochrome Macro Hub GUI, Sidebar, Keybind Manager, VIP & Colored Log
; ============================================================================

MacroDefs() {
    return [
        {id: "present_delivery", name: "Present Delivery", sub: "Christmas Event",     active: true},
        {id: "bakery",           name: "Bakery",           sub: "Cookie Macro",        active: true},
        {id: "stockings",        name: "Stockings",        sub: "Frozen Stocking",     active: true},
        {id: "session_guard",    name: "Session Guard",    sub: "Keep-Alive & Rejoin", active: true},
        {id: "future_slot",      name: "+ Future Macro",   sub: "Coming soon",         active: false}
    ]
}

KeybindDefs() {
    return [
        {field: "keyStart",     ini: "StartKey",     label: "Start",       def: "F1", allowMods: true,  isAxe: false},
        {field: "keyStop",      ini: "StopKey",      label: "Stop",        def: "F2", allowMods: true,  isAxe: false},
        {field: "keyClose",     ini: "CloseKey",     label: "Force Close", def: "F3", allowMods: true,  isAxe: false},
        {field: "keyCalibrate", ini: "CalibrateKey", label: "Calibrate",   def: "F4", allowMods: true,  isAxe: false},
        {field: "keyReload",    ini: "ReloadKey",    label: "Reload",      def: "F5", allowMods: true,  isAxe: false},
        {field: "keySaveTp",    ini: "SaveTpKey",    label: "Save TP",     def: "F6", allowMods: true,  isAxe: false},
        {field: "keyPause",     ini: "PauseKey",     label: "Pause",       def: "F8", allowMods: true,  isAxe: false},
        {field: "keyAxe",       ini: "AxeKey",       label: "Axe Slot",    def: "1",  allowMods: false, isAxe: true}
    ]
}

FormatKeyLabel(spec) {
    s := Trim(String(spec))
    if (s = "")
        return "—"
    prefix := ""
    while (s != "") {
        ch := SubStr(s, 1, 1)
        if (ch = "^")
            prefix .= "Ctrl+", s := SubStr(s, 2)
        else if (ch = "!")
            prefix .= "Alt+", s := SubStr(s, 2)
        else if (ch = "+")
            prefix .= "Shift+", s := SubStr(s, 2)
        else if (ch = "$" || ch = "*" || ch = "~")
            s := SubStr(s, 2)
        else
            break
    }
    if (StrLen(s) = 1)
        s := StrUpper(s)
    return prefix s
}

BaseKeyName(spec) {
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

KeyMods(spec) {
    s := Trim(String(spec))
    mods := ""
    while (s != "") {
        ch := SubStr(s, 1, 1)
        if (ch = "^" || ch = "!" || ch = "+")
            mods .= ch, s := SubStr(s, 2)
        else if (ch = "$" || ch = "*" || ch = "~")
            s := SubStr(s, 2)
        else
            break
    }
    return mods
}

NormalizeHotkeySpec(spec) {
    return StrLower(KeyMods(spec) BaseKeyName(spec))
}

TrackCtrl(list, ctrl) {
    list.Push(ctrl)
    return ctrl
}

InitGui() {
    global Ui
    DllCall("LoadLibrary", "str", "Msftedit.dll", "ptr")
    uiState := LoadUiState()
    Ui.activeMacro := uiState.activeMacro

    g := Gui("-MaximizeBox", "Macro Hub — Present Delivery")
    g.BackColor := "0A0A0C"
    g.MarginX := 0
    g.MarginY := 0
    Ui.win := g
    Ui.pagePd := []
    Ui.pageBakery := []
    Ui.pageStockings := []
    Ui.pageReconnect := []
    Ui.pageFuture := []

    try {
        DllCall("dwmapi\DwmSetWindowAttribute", "ptr", g.Hwnd, "uint", 20, "int*", 1, "uint", 4)
        DllCall("dwmapi\DwmSetWindowAttribute", "ptr", g.Hwnd, "uint", 35, "uint*", 0x000C0A0A, "uint", 4)
        DllCall("dwmapi\DwmSetWindowAttribute", "ptr", g.Hwnd, "uint", 36, "uint*", 0x00FFFFFF, "uint", 4)
    }

    ; --- Sidebar ---
    g.Add("Text", "x0 y0 w156 h670 +Disabled Background0D0D10")
    g.Add("Text", "x156 y0 w1 h670 Background26262A")

    g.SetFont("s12 Bold cFFFFFF", "Segoe UI")
    g.Add("Text", "x16 y16 w130 h22 Background0D0D10", "SFC's Macros")
    g.SetFont("s7 Norm c71717A", "Segoe UI")
    g.Add("Text", "x16 y60 w124 h1 Background222226")

    g.SetFont("s7 Bold c71717A", "Segoe UI")
    g.Add("Text", "x16 y74 w124 h14 Background0D0D10", "MACROS")

    Ui.navItems := Map()
    ny := 94
    for m in MacroDefs() {
        isSel := (m.id = Ui.activeMacro)
        bar := g.Add("Text", Format("x0 y{} w3 h44 BackgroundFFFFFF", ny))
        bar.Visible := isSel
        bg := g.Add("Text", Format("x3 y{} w153 h44 +Disabled Background{}", ny, isSel ? "18181D" : "0D0D10"))
        g.SetFont("s9 " (isSel ? "Bold" : "Norm") " c" (m.active ? (isSel ? "FFFFFF" : "A1A1AA") : "52525B"), "Segoe UI")
        title := g.Add("Text", Format("x16 y{} w132 h18 Background{}", ny + 7, isSel ? "18181D" : "0D0D10"), m.name)
        g.SetFont("s7 Norm c" (m.active ? "71717A" : "3F3F46"), "Segoe UI")
        sub := g.Add("Text", Format("x16 y{} w132 h14 Background{}", ny + 25, isSel ? "18181D" : "0D0D10"), m.sub)
        OnNavClick(title, m.id)
        OnNavClick(sub, m.id)
        Ui.navItems[m.id] := {bar: bar, bg: bg, title: title, sub: sub, active: m.active}
        ny += 48
    }

    AddMiniButton(g, 16, 574, 124, 24, "Check updates", (*) => CheckUpdatesFromGui())
    g.Add("Text", "x16 y608 w124 h1 Background222226")
    g.SetFont("s7 Norm c52525B", "Segoe UI")
    g.Add("Text", "x16 y618 w124 h14 Background0D0D10", "OCR auto-clean: 8h")
    g.SetFont("s7 Norm c3F3F46", "Segoe UI")
    g.Add("Text", "x16 y634 w124 h14 Background0D0D10", "v" Updater.CurrentVersion() "  ·  Present Delivery")

    ; --- Page: Present Delivery ---
    pd := Ui.pagePd

    ; Header
    g.SetFont("s14 Bold cFFFFFF", "Segoe UI")
    TrackCtrl(pd, g.Add("Text", "x175 y14 w420 h26 Background0A0A0C", "PRESENT DELIVERY"))
    g.SetFont("s8 Norm c71717A", "Segoe UI")
    TrackCtrl(pd, g.Add("Text", "x176 y40 w420 h16 Background0A0A0C", "Rebirth Champions: Ultimate  ·  Christmas Event"))

    ; Status pill (top-right)
    TrackCtrl(pd, g.Add("Text", "x769 y23 w122 h26 +Disabled Background121215"))
    for e in AddBorderRect(g, 768, 22, 124, 28, "26262A")
        TrackCtrl(pd, e)
    g.SetFont("s9 Bold cA1A1AA", "Segoe UI")
    Ui.statusDot := TrackCtrl(pd, g.Add("Text", "x779 y25 w14 h22 +0x200 Background121215", "●"))
    g.SetFont("s8 Bold cE4E4E7", "Segoe UI")
    Ui.statusText := TrackCtrl(pd, g.Add("Text", "x795 y25 w90 h22 +0x200 Background121215", "READY"))

    ; Header divider
    TrackCtrl(pd, g.Add("Text", "x175 y66 w717 h1 Background26262A"))

    ; Action Bar (5 buttons, total width 717: 175..892)
    Ui.actionBtns := Map()
    Ui.actionBtns["start"] := AddFlatButton(g, 175, 78, 142, 34, "Start  [" FormatKeyLabel(Cfg.keyStart) "]", true, (*) => Guarded(HourlyRun), pd)
    Ui.actionBtns["pause"] := AddFlatButton(g, 325, 78, 138, 34, "Pause  [" FormatKeyLabel(Cfg.keyPause) "]", false, (*) => TogglePause(), pd)
    Ui.actionBtns["stop"]  := AddFlatButton(g, 471, 78, 132, 34, "Stop  [" FormatKeyLabel(Cfg.keyStop) "]", false, (*) => StopRunAction(), pd)
    Ui.actionBtns["cal"]   := AddFlatButton(g, 611, 78, 164, 34, "Calibrate  [" FormatKeyLabel(Cfg.keyCalibrate) "]", false, (*) => ResetCalibration(), pd)
    Ui.actionBtns["close"] := AddFlatButton(g, 783, 78, 109, 34, "Close  [" FormatKeyLabel(Cfg.keyClose) "]", false, (*) => ForceCloseAction("GUI close button"), pd)

    ; Left Card: Delivery Log
    TrackCtrl(pd, g.Add("Text", "x176 y125 w454 h348 +Disabled Background121215"))
    for e in AddBorderRect(g, 175, 124, 456, 350, "26262A")
        TrackCtrl(pd, e)

    g.SetFont("s8 Bold cA1A1AA", "Segoe UI")
    TrackCtrl(pd, g.Add("Text", "x189 y135 w200 h20 +0x200 Background121215", "DELIVERY LOG"))
    AddMiniButton(g, 483, 134, 54, 22, "Clear", (*) => ClearLogView(), pd)
    AddMiniButton(g, 543, 134, 74, 22, "Open Logs", (*) => OpenLogsFolder(), pd)
    TrackCtrl(pd, g.Add("Text", "x189 y161 w428 h1 Background222226"))

    re := g.Add("Custom", "ClassRichEdit50W x186 y168 w434 h295 +0x200844 -E0x200")
    TrackCtrl(pd, re)
    Ui.logCtrl := re
    Ui.logHwnd := re.Hwnd
    SendMessage(0x0443, 0, 0x00151212, re.Hwnd)       ; EM_SETBKGNDCOLOR -> #121215
    SendMessage(0x00D3, 3, (6 << 16) | 6, re.Hwnd)    ; EM_SETMARGINS (L/R 6px)
    try DllCall("uxtheme\SetWindowTheme", "ptr", re.Hwnd, "str", "DarkMode_Explorer", "ptr", 0)
    SetRichEditFormat(re.Hwnd, 0x00F5F4F4)

    ; Right Card: Keybinds
    TrackCtrl(pd, g.Add("Text", "x644 y125 w247 h348 +Disabled Background121215"))
    for e in AddBorderRect(g, 643, 124, 249, 350, "26262A")
        TrackCtrl(pd, e)

    g.SetFont("s8 Bold cA1A1AA", "Segoe UI")
    TrackCtrl(pd, g.Add("Text", "x657 y135 w140 h20 +0x200 Background121215", "KEYBINDS"))
    AddMiniButton(g, 822, 134, 56, 22, "Reset", (*) => ResetKeybindsToDefault(), pd)
    TrackCtrl(pd, g.Add("Text", "x657 y161 w221 h1 Background222226"))

    g.SetFont("s7 Norm c71717A", "Segoe UI")
    TrackCtrl(pd, g.Add("Text", "x657 y167 w221 h14 Background121215", "Click a bind, press key (Esc cancels)"))

    Ui.bindBtns := Map()
    y := 188
    for def in KeybindDefs() {
        g.SetFont("s9 Norm cD4D4D8", "Segoe UI")
        TrackCtrl(pd, g.Add("Text", "x657 y" y " w108 h24 +0x200 Background121215", def.label))
        val := FormatKeyLabel(Cfg.%def.field%)
        btn := AddKeyBadge(g, 770, y, 108, 24, val, def, pd)
        Ui.bindBtns[def.field] := btn
        y += 30
    }

    TrackCtrl(pd, g.Add("Text", "x657 y433 w221 h1 Background222226"))
    g.SetFont("s7 Norm c71717A", "Segoe UI")
    Ui.calHint := TrackCtrl(pd, g.Add("Text", "x657 y440 w221 h14 Background121215", CalibrateHintText()))
    Ui.calSub := TrackCtrl(pd, g.Add("Text", "x657 y455 w221 h14 Background121215", CalibrateSubText()))

    ; Bottom Card: Options & Webhook (auto-reconnect & keep-alive moved to Session Guard)
    TrackCtrl(pd, g.Add("Text", "x176 y487 w715 h164 +Disabled Background121215"))
    for e in AddBorderRect(g, 175, 486, 717, 166, "26262A")
        TrackCtrl(pd, e)

    g.SetFont("s8 Bold cA1A1AA", "Segoe UI")
    TrackCtrl(pd, g.Add("Text", "x189 y495 w240 h18 +0x200 Background121215", "OPTIONS  &  WEBHOOK"))
    g.SetFont("s7 Norm c71717A", "Segoe UI")
    TrackCtrl(pd, g.Add("Text", "x450 y497 w428 h14 +Right Background121215", "Runs alongside SessionGuard.ahk & other scripts"))
    TrackCtrl(pd, g.Add("Text", "x189 y518 w689 h1 Background222226"))

    g.SetFont("s9 Norm cD4D4D8", "Segoe UI")
    TrackCtrl(pd, g.Add("Text", "x189 y534 w66 h26 +0x200 Background121215", "Idle Mode"))
    g.SetFont("s9 Norm cFFFFFF", "Segoe UI")
    Ui.pdIdleDdl := TrackCtrl(pd, g.Add("DropDownList", "x258 y536 w124 Background1A1A1E cFFFFFF", ["Egg", "Snow", "Egg + Minigame"]))
    try DllCall("uxtheme\SetWindowTheme", "ptr", Ui.pdIdleDdl.Hwnd, "str", "DarkMode_CFD", "ptr", 0)
    curIdle := NormalizeIdleMode(Cfg.idleMode)
    Ui.pdIdleDdl.Choose(curIdle = "snow" ? 2 : curIdle = "egg_minigame" ? 3 : 1)
    Ui.pdIdleDdl.OnEvent("Change", (*) => ChangePdIdleMode())

    Ui.btnOcrFail := AddToggleButton(g, 390, 534, 162, 26, "OCR Fail Captures", Cfg.traceOcrFail, (*) => ToggleTraceOcrFail(), pd)
    AddMiniButton(g, 562, 534, 150, 26, "Open Session Guard", (*) => SwitchMacro("session_guard"), pd)
    g.SetFont("s7 Norm c71717A", "Segoe UI")
    TrackCtrl(pd, g.Add("Text", "x720 y540 w158 h14 +Right Background121215", "VIP & 276 are per-account"))

    g.SetFont("s9 Norm cD4D4D8", "Segoe UI")
    TrackCtrl(pd, g.Add("Text", "x189 y578 w56 h24 +0x200 Background121215", "Webhook"))
    g.SetFont("s8 Norm cA1A1AA", "Segoe UI")
    Ui.webhookText := TrackCtrl(pd, g.Add("Text", "x250 y578 w380 h24 +0x200 Background121215", WebhookStatusText()))
    AddMiniButton(g, 638, 578, 52, 24, "Test", (*) => TestWebhookFromGui(), pd)
    AddMiniButton(g, 696, 578, 96, 24, "Set webhook", (*) => SetWebhookFromGui(), pd)
    AddMiniButton(g, 800, 578, 78, 24, "Clear", (*) => ClearWebhookFromGui(), pd)

    g.SetFont("s7 Norm c52525B", "Segoe UI")
    TrackCtrl(pd, g.Add("Text", "x189 y618 w689 h16 Background121215", "Tip: Session Guard waits while Present Delivery is busy and runs 10m keep-alives after hatching (or before the full hour if <10m left)."))

    ; --- Page: Bakery (Christmas Bakery Cookie Macro) ---
    bk := Ui.pageBakery

    g.SetFont("s14 Bold cFFFFFF", "Segoe UI")
    TrackCtrl(bk, g.Add("Text", "x175 y14 w420 h26 Background0A0A0C", "BAKERY"))
    g.SetFont("s8 Norm c71717A", "Segoe UI")
    TrackCtrl(bk, g.Add("Text", "x176 y40 w540 h16 Background0A0A0C", "Christmas Bakery Cookie Loop  ·  Standalone AHK Process"))

    TrackCtrl(bk, g.Add("Text", "x769 y23 w122 h26 +Disabled Background121215"))
    for e in AddBorderRect(g, 768, 22, 124, 28, "26262A")
        TrackCtrl(bk, e)
    g.SetFont("s9 Bold cA1A1AA", "Segoe UI")
    Ui.bakStatusDot := TrackCtrl(bk, g.Add("Text", "x779 y25 w14 h22 +0x200 Background121215", "●"))
    g.SetFont("s8 Bold cE4E4E7", "Segoe UI")
    Ui.bakStatusText := TrackCtrl(bk, g.Add("Text", "x795 y25 w90 h22 +0x200 Background121215", "STOPPED"))

    TrackCtrl(bk, g.Add("Text", "x175 y66 w717 h1 Background26262A"))

    LoadBakeryKeybinds()
    Ui.bakActionBtns := Map()
    Ui.bakActionBtns["start"]    := AddFlatButton(g, 175, 78, 150, 34, "Start  [" FormatKeyLabel(Ui.bakKeys.keyStart) "]", true, (*) => StartBakeryFromGui(), bk)
    Ui.bakActionBtns["pause"]    := AddFlatButton(g, 333, 78, 150, 34, "Pause  [" FormatKeyLabel(Ui.bakKeys.keyPause) "]", false, (*) => TogglePauseBakeryFromGui(), bk)
    Ui.bakActionBtns["stop"]     := AddFlatButton(g, 491, 78, 134, 34, "Stop  [" FormatKeyLabel(Ui.bakKeys.keyStop) "]", false, (*) => StopBakeryFromGui(), bk)
    Ui.bakActionBtns["saveCoin"] := AddFlatButton(g, 633, 78, 146, 34, "Save Coin  [" FormatKeyLabel(Ui.bakKeys.keySaveCoin) "]", false, (*) => SaveBakeryCoinBtn(), bk)
    AddFlatButton(g, 787, 78, 105, 34, "Timings", false, (*) => OpenSettingsIni(), bk)

    ; Settings & Stats Card
    TrackCtrl(bk, g.Add("Text", "x176 y125 w715 h146 +Disabled Background121215"))
    for e in AddBorderRect(g, 175, 124, 717, 148, "26262A")
        TrackCtrl(bk, e)
    g.SetFont("s8 Bold cA1A1AA", "Segoe UI")
    TrackCtrl(bk, g.Add("Text", "x189 y135 w200 h18 +0x200 Background121215", "BAKERY SETTINGS"))
    g.SetFont("s7 Norm c71717A", "Segoe UI")
    Ui.bakStatsText := TrackCtrl(bk, g.Add("Text", "x390 y137 w488 h14 +Right Background121215", "Made: 0  ·  Sold: 0  ·  VIP: 0  ·  Dev: 0  ·  Last: —"))
    TrackCtrl(bk, g.Add("Text", "x189 y158 w689 h1 Background222226"))

    g.SetFont("s9 Norm cD4D4D8", "Segoe UI")
    TrackCtrl(bk, g.Add("Text", "x189 y170 w52 h24 +0x200 Background121215", "Min VIP"))
    for e in AddBorderRect(g, 243, 170, 92, 24, "303036")
        TrackCtrl(bk, e)
    g.SetFont("s8 Norm cFFFFFF", "Consolas")
    Ui.bakMinValEdit := TrackCtrl(bk, g.Add("Edit", "x245 y172 w88 h20 -E0x200 +Background1A1A1E cFFFFFF", BakeryIniGet("MinVipValue", "100")))
    AddMiniButton(g, 341, 170, 48, 24, "Save", (*) => SaveBakeryMinValue(), bk)

    g.SetFont("s9 Norm cD4D4D8", "Segoe UI")
    TrackCtrl(bk, g.Add("Text", "x403 y170 w56 h24 +0x200 Background121215", "Min Dev"))
    for e in AddBorderRect(g, 461, 170, 92, 24, "303036")
        TrackCtrl(bk, e)
    g.SetFont("s8 Norm cFFFFFF", "Consolas")
    Ui.bakMinDevEdit := TrackCtrl(bk, g.Add("Edit", "x463 y172 w88 h20 -E0x200 +Background1A1A1E cFFFFFF", BakeryIniGet("MinDevValue", "50000")))
    AddMiniButton(g, 559, 170, 48, 24, "Save", (*) => SaveBakeryMinDevValue(), bk)

    g.SetFont("s7 Norm c71717A", "Segoe UI")
    Ui.bakCoinText := TrackCtrl(bk, g.Add("Text", "x615 y175 w263 h14 +Right Background121215", BakeryCoinHintText()))

    Ui.bakBtnVip := AddToggleButton(g, 189, 206, 142, 26, "Wait VIP", BakeryIniGet("WaitForVip", "1") != "0", (*) => ToggleBakeryIni("WaitForVip", Ui.bakBtnVip, "1"), bk)
    Ui.bakBtnDev := AddToggleButton(g, 339, 206, 142, 26, "Wait Dev", BakeryIniGet("WaitForDev", "0") != "0", (*) => ToggleBakeryIni("WaitForDev", Ui.bakBtnDev, "0"), bk)
    Ui.bakBtnSeller := AddToggleButton(g, 489, 206, 194, 26, "Auto-Disable Seller", BakeryIniGet("AutoDisableSeller", "1") != "0", (*) => ToggleBakeryIni("AutoDisableSeller", Ui.bakBtnSeller, "1"), bk)
    Ui.bakBtnReset := AddToggleButton(g, 691, 206, 187, 26, "TP Reset", BakeryIniGet("ResetByTeleport", "1") != "0", (*) => ToggleBakeryIni("ResetByTeleport", Ui.bakBtnReset, "1"), bk)

    g.SetFont("s7 Norm c52525B", "Segoe UI")
    TrackCtrl(bk, g.Add("Text", "x189 y244 w689 h16 Background121215", "Flow: Dough -> Cutter -> Oven -> Decor -> >=Min Dev? Dev only | >=Min VIP? VIP/Dev | else Sell Shelf (smart E-retry)."))

    ; Bakery Log Card (left, matches Present Delivery layout)
    TrackCtrl(bk, g.Add("Text", "x176 y285 w454 h366 +Disabled Background121215"))
    for e in AddBorderRect(g, 175, 284, 456, 368, "26262A")
        TrackCtrl(bk, e)
    g.SetFont("s8 Bold cA1A1AA", "Segoe UI")
    TrackCtrl(bk, g.Add("Text", "x189 y294 w200 h18 +0x200 Background121215", "BAKERY LOG"))
    AddMiniButton(g, 483, 293, 54, 22, "Clear", (*) => ClearBakeryLogView(), bk)
    AddMiniButton(g, 543, 293, 74, 22, "Open Logs", (*) => OpenLogsFolder(), bk)
    TrackCtrl(bk, g.Add("Text", "x189 y318 w428 h1 Background222226"))

    bakRe := g.Add("Custom", "ClassRichEdit50W x186 y324 w434 h320 +0x200844 -E0x200")
    TrackCtrl(bk, bakRe)
    Ui.bakLogHwnd := bakRe.Hwnd
    SendMessage(0x0443, 0, 0x00151212, bakRe.Hwnd)
    SendMessage(0x00D3, 3, (6 << 16) | 6, bakRe.Hwnd)
    try DllCall("uxtheme\SetWindowTheme", "ptr", bakRe.Hwnd, "str", "DarkMode_Explorer", "ptr", 0)
    SetRichEditFormat(bakRe.Hwnd, 0x00F5F4F4)

    ; Bakery Keybinds Card (right)
    TrackCtrl(bk, g.Add("Text", "x644 y285 w247 h366 +Disabled Background121215"))
    for e in AddBorderRect(g, 643, 284, 249, 368, "26262A")
        TrackCtrl(bk, e)
    g.SetFont("s8 Bold cA1A1AA", "Segoe UI")
    TrackCtrl(bk, g.Add("Text", "x657 y294 w140 h20 +0x200 Background121215", "KEYBINDS"))
    AddMiniButton(g, 822, 293, 56, 22, "Reset", (*) => ResetBakeryKeybindsToDefault(), bk)
    TrackCtrl(bk, g.Add("Text", "x657 y318 w221 h1 Background222226"))

    g.SetFont("s7 Norm c71717A", "Segoe UI")
    TrackCtrl(bk, g.Add("Text", "x657 y326 w221 h14 Background121215", "Click a bind, press key (Esc cancels)"))

    Ui.bakBindBtns := Map()
    by := 350
    for def in BakeryKeybindDefs() {
        g.SetFont("s9 Norm cD4D4D8", "Segoe UI")
        TrackCtrl(bk, g.Add("Text", "x657 y" by " w108 h24 +0x200 Background121215", def.label))
        val := FormatKeyLabel(Ui.bakKeys.%def.field%)
        btn := AddBakeryKeyBadge(g, 770, by, 108, 24, val, def, bk)
        Ui.bakBindBtns[def.field] := btn
        by += 36
    }

    TrackCtrl(bk, g.Add("Text", "x657 y590 w221 h1 Background222226"))
    g.SetFont("s7 Norm c71717A", "Segoe UI")
    TrackCtrl(bk, g.Add("Text", "x657 y602 w221 h36 Background121215", "Keys follow the open tab.`nOpen Bakery to use Bakery binds.`nWindow auto-resizes to 1024x768."))

    for c in bk
        c.Visible := false

    ; --- Page: Stockings (Frozen Stocking Opener) ---
    sk := Ui.pageStockings

    g.SetFont("s14 Bold cFFFFFF", "Segoe UI")
    TrackCtrl(sk, g.Add("Text", "x175 y14 w420 h26 Background0A0A0C", "STOCKINGS"))
    g.SetFont("s8 Norm c71717A", "Segoe UI")
    TrackCtrl(sk, g.Add("Text", "x176 y40 w540 h16 Background0A0A0C", "Frozen Stocking Opener  ·  Standalone AHK Process"))

    TrackCtrl(sk, g.Add("Text", "x769 y23 w122 h26 +Disabled Background121215"))
    for e in AddBorderRect(g, 768, 22, 124, 28, "26262A")
        TrackCtrl(sk, e)
    g.SetFont("s9 Bold cA1A1AA", "Segoe UI")
    Ui.stkStatusDot := TrackCtrl(sk, g.Add("Text", "x779 y25 w14 h22 +0x200 Background121215", "●"))
    g.SetFont("s8 Bold cE4E4E7", "Segoe UI")
    Ui.stkStatusText := TrackCtrl(sk, g.Add("Text", "x795 y25 w90 h22 +0x200 Background121215", "STOPPED"))

    TrackCtrl(sk, g.Add("Text", "x175 y66 w717 h1 Background26262A"))

    LoadStockingsKeybinds()
    Ui.stkActionBtns := Map()
    Ui.stkActionBtns["start"] := AddFlatButton(g, 175, 78, 172, 34, "Start  [" FormatKeyLabel(Ui.stkKeys.keyStart) "]", true, (*) => StartStockingsFromGui(), sk)
    Ui.stkActionBtns["pause"] := AddFlatButton(g, 355, 78, 168, 34, "Pause  [" FormatKeyLabel(Ui.stkKeys.keyPause) "]", false, (*) => TogglePauseStockingsFromGui(), sk)
    Ui.stkActionBtns["stop"]  := AddFlatButton(g, 531, 78, 152, 34, "Stop  [" FormatKeyLabel(Ui.stkKeys.keyStop) "]", false, (*) => StopStockingsFromGui(), sk)
    Ui.stkActionBtns["close"] := AddFlatButton(g, 691, 78, 100, 34, "Close  [" FormatKeyLabel(Ui.stkKeys.keyClose) "]", false, (*) => ForceCloseAction("GUI close button"), sk)
    AddFlatButton(g, 799, 78, 93, 34, "Settings", false, (*) => OpenSettingsIni(), sk)

    ; Settings & Stats Card
    TrackCtrl(sk, g.Add("Text", "x176 y125 w715 h146 +Disabled Background121215"))
    for e in AddBorderRect(g, 175, 124, 717, 148, "26262A")
        TrackCtrl(sk, e)
    g.SetFont("s8 Bold cA1A1AA", "Segoe UI")
    TrackCtrl(sk, g.Add("Text", "x189 y135 w200 h18 +0x200 Background121215", "STOCKINGS SETTINGS"))
    g.SetFont("s7 Norm c71717A", "Segoe UI")
    Ui.stkStatsText := TrackCtrl(sk, g.Add("Text", "x390 y137 w488 h14 +Right Background121215", "Runs: 0  ·  Opened: 0  ·  Arrow Fixes: 0  ·  Last: —"))
    TrackCtrl(sk, g.Add("Text", "x189 y158 w689 h1 Background222226"))

    g.SetFont("s9 Norm cD4D4D8", "Segoe UI")
    TrackCtrl(sk, g.Add("Text", "x189 y170 w108 h24 +0x200 Background121215", "Retry Delay (s)"))
    for e in AddBorderRect(g, 301, 170, 120, 24, "303036")
        TrackCtrl(sk, e)
    g.SetFont("s8 Norm cFFFFFF", "Consolas")
    Ui.stkRetryEdit := TrackCtrl(sk, g.Add("Edit", "x303 y172 w116 h20 -E0x200 +Background1A1A1E cFFFFFF", StockingsIniGet("RetrySec", "60")))
    AddMiniButton(g, 429, 170, 64, 24, "Save", (*) => SaveStockingsRetrySec(), sk)
    g.SetFont("s7 Norm c71717A", "Segoe UI")
    TrackCtrl(sk, g.Add("Text", "x505 y175 w373 h14 +Right Background121215", "Waits while 'Stop Opening' is visible; refuses non-Frozen"))

    Ui.stkBtnLoop := AddToggleButton(g, 189, 206, 218, 26, "Auto-Loop", StockingsIniGet("AutoLoop", "1") != "0", (*) => ToggleStockingsIni("AutoLoop", Ui.stkBtnLoop, "1"), sk)
    Ui.stkBtnOpenAll := AddToggleButton(g, 419, 206, 226, 26, "Open All", StockingsIniGet("OpenAll", "1") != "0", (*) => ToggleStockingsIni("OpenAll", Ui.stkBtnOpenAll, "1"), sk)
    Ui.stkBtnTrace := AddToggleButton(g, 657, 206, 221, 26, "Trace Frames", StockingsIniGet("Trace", "0") != "0", (*) => ToggleStockingsIni("Trace", Ui.stkBtnTrace, "0"), sk)

    g.SetFont("s7 Norm c52525B", "Segoe UI")
    TrackCtrl(sk, g.Add("Text", "x189 y244 w689 h16 Background121215", "Flow: Remote -> Event tab -> Scroll to Stockings -> Open -> Confirm Frozen Stocking (else <- until Frozen) -> Open All -> Monitor."))

    ; Stockings Log Card
    TrackCtrl(sk, g.Add("Text", "x176 y285 w454 h366 +Disabled Background121215"))
    for e in AddBorderRect(g, 175, 284, 456, 368, "26262A")
        TrackCtrl(sk, e)
    g.SetFont("s8 Bold cA1A1AA", "Segoe UI")
    TrackCtrl(sk, g.Add("Text", "x189 y294 w200 h18 +0x200 Background121215", "STOCKINGS LOG"))
    AddMiniButton(g, 483, 293, 54, 22, "Clear", (*) => ClearStockingsLogView(), sk)
    AddMiniButton(g, 543, 293, 74, 22, "Open Logs", (*) => OpenLogsFolder(), sk)
    TrackCtrl(sk, g.Add("Text", "x189 y318 w428 h1 Background222226"))

    stkRe := g.Add("Custom", "ClassRichEdit50W x186 y324 w434 h320 +0x200844 -E0x200")
    TrackCtrl(sk, stkRe)
    Ui.stkLogHwnd := stkRe.Hwnd
    SendMessage(0x0443, 0, 0x00151212, stkRe.Hwnd)
    SendMessage(0x00D3, 3, (6 << 16) | 6, stkRe.Hwnd)
    try DllCall("uxtheme\SetWindowTheme", "ptr", stkRe.Hwnd, "str", "DarkMode_Explorer", "ptr", 0)
    SetRichEditFormat(stkRe.Hwnd, 0x00F5F4F4)

    ; Stockings Keybinds Card
    TrackCtrl(sk, g.Add("Text", "x644 y285 w247 h366 +Disabled Background121215"))
    for e in AddBorderRect(g, 643, 284, 249, 368, "26262A")
        TrackCtrl(sk, e)
    g.SetFont("s8 Bold cA1A1AA", "Segoe UI")
    TrackCtrl(sk, g.Add("Text", "x657 y294 w140 h20 +0x200 Background121215", "KEYBINDS"))
    AddMiniButton(g, 822, 293, 56, 22, "Reset", (*) => ResetStockingsKeybindsToDefault(), sk)
    TrackCtrl(sk, g.Add("Text", "x657 y318 w221 h1 Background222226"))

    g.SetFont("s7 Norm c71717A", "Segoe UI")
    TrackCtrl(sk, g.Add("Text", "x657 y326 w221 h14 Background121215", "Click a bind, press key (Esc cancels)"))

    Ui.stkBindBtns := Map()
    sy := 350
    for def in StockingsKeybindDefs() {
        g.SetFont("s9 Norm cD4D4D8", "Segoe UI")
        TrackCtrl(sk, g.Add("Text", "x657 y" sy " w108 h24 +0x200 Background121215", def.label))
        val := FormatKeyLabel(Ui.stkKeys.%def.field%)
        btn := AddStockingsKeyBadge(g, 770, sy, 108, 24, val, def, sk)
        Ui.stkBindBtns[def.field] := btn
        sy += 36
    }

    TrackCtrl(sk, g.Add("Text", "x657 y590 w221 h1 Background222226"))
    g.SetFont("s7 Norm c71717A", "Segoe UI")
    TrackCtrl(sk, g.Add("Text", "x657 y602 w221 h36 Background121215", "Keys follow the open tab.`nOpen Stockings to use its binds.`nWindow auto-resizes to 800x600."))

    for c in sk
        c.Visible := false

    ; --- Page: Session Guard (Multi-Account Keep-Alive & Rejoin) ---
    rc := Ui.pageReconnect

    g.SetFont("s14 Bold cFFFFFF", "Segoe UI")
    TrackCtrl(rc, g.Add("Text", "x175 y14 w420 h26 Background0A0A0C", "SESSION GUARD"))
    g.SetFont("s8 Norm c71717A", "Segoe UI")
    TrackCtrl(rc, g.Add("Text", "x176 y40 w540 h16 Background0A0A0C", "Multi-Account 10m Keep-Alive & Auto-Rejoin  ·  Standalone AHK Process"))

    TrackCtrl(rc, g.Add("Text", "x769 y23 w122 h26 +Disabled Background121215"))
    for e in AddBorderRect(g, 768, 22, 124, 28, "26262A")
        TrackCtrl(rc, e)
    g.SetFont("s9 Bold cA1A1AA", "Segoe UI")
    Ui.recStatusDot := TrackCtrl(rc, g.Add("Text", "x779 y25 w14 h22 +0x200 Background121215", "●"))
    g.SetFont("s8 Bold cE4E4E7", "Segoe UI")
    Ui.recStatusText := TrackCtrl(rc, g.Add("Text", "x795 y25 w90 h22 +0x200 Background121215", "STOPPED"))

    TrackCtrl(rc, g.Add("Text", "x175 y66 w717 h1 Background26262A"))

    AddFlatButton(g, 175, 78, 150, 34, "Start Guard", true, (*) => StartReconnectFromGui(), rc)
    AddFlatButton(g, 333, 78, 140, 34, "Stop Guard", false, (*) => StopReconnectFromGui(), rc)
    AddFlatButton(g, 481, 78, 150, 34, "Keep-Alive Now", false, (*) => KeepAliveNowFromGui(), rc)
    AddFlatButton(g, 639, 78, 144, 34, "+ Add Account", false, (*) => AddReconnectAccount(), rc)
    AddFlatButton(g, 791, 78, 101, 34, "Refresh", false, (*) => RefreshReconnectList(true), rc)

    ; Accounts List Card
    TrackCtrl(rc, g.Add("Text", "x176 y125 w715 h226 +Disabled Background121215"))
    for e in AddBorderRect(g, 175, 124, 717, 228, "26262A")
        TrackCtrl(rc, e)
    g.SetFont("s8 Bold cA1A1AA", "Segoe UI")
    TrackCtrl(rc, g.Add("Text", "x189 y135 w160 h18 +0x200 Background121215", "ACCOUNTS"))
    g.SetFont("s7 Norm c71717A", "Segoe UI")
    Ui.recKeepAliveInfo := TrackCtrl(rc, g.Add("Text", "x340 y137 w538 h14 +Right Background121215", "Keep-alive: every 10m (paused while macros are busy)"))
    TrackCtrl(rc, g.Add("Text", "x189 y158 w689 h1 Background222226"))

    g.SetFont("s8 Norm cE4E4E7", "Segoe UI")
    lv := g.Add("ListView", "x189 y166 w689 h174 -Multi +Report +NoSortHdr +Background121215 cE4E4E7", ["Account", "Status", "Login", "VIP", "Err 276", "PD", "Window"])
    try DllCall("uxtheme\SetWindowTheme", "ptr", lv.Hwnd, "str", "DarkMode_Explorer", "ptr", 0)
    lv.ModifyCol(1, 145)
    lv.ModifyCol(2, 92)
    lv.ModifyCol(3, 72)
    lv.ModifyCol(4, 62)
    lv.ModifyCol(5, 70)
    lv.ModifyCol(6, 54)
    lv.ModifyCol(7, 172)
    lv.OnEvent("ItemSelect", OnReconnectRowSelect)
    Ui.recLv := lv
    TrackCtrl(rc, lv)

    ; Selected Account Controls Card
    TrackCtrl(rc, g.Add("Text", "x176 y365 w715 h112 +Disabled Background121215"))
    for e in AddBorderRect(g, 175, 364, 717, 114, "26262A")
        TrackCtrl(rc, e)
    g.SetFont("s8 Bold cA1A1AA", "Segoe UI")
    Ui.recSelLabel := TrackCtrl(rc, g.Add("Text", "x189 y374 w420 h18 +0x200 Background121215", "SELECTED ACCOUNT:  (none)"))
    g.SetFont("s7 Norm c71717A", "Segoe UI")
    TrackCtrl(rc, g.Add("Text", "x610 y376 w268 h14 +Right Background121215", "Credentials encrypted outside repo folder"))
    TrackCtrl(rc, g.Add("Text", "x189 y396 w689 h1 Background222226"))

    Ui.recBtnEnabled := AddToggleButton(g, 189, 405, 134, 24, "Enabled", false, (*) => ToggleSelectedEnabled(), rc)
    Ui.recBtn276 := AddToggleButton(g, 331, 405, 166, 24, "Rejoin on 276", false, (*) => ToggleSelected276(), rc)
    Ui.recBtnPd := AddToggleButton(g, 505, 405, 146, 24, "Use for PD", false, (*) => ToggleSelectedPd(), rc)
    AddMiniButton(g, 659, 405, 106, 24, "Rename", (*) => RenameSelectedAccount(), rc)
    AddMiniButton(g, 773, 405, 105, 24, "Remove", (*) => RemoveSelectedAccount(), rc)

    AddMiniButton(g, 189, 439, 108, 24, "Set account", (*) => SetSelectedCookie(), rc)
    AddMiniButton(g, 305, 439, 92, 24, "Forget login", (*) => ForgetSelectedCookie(), rc)
    AddMiniButton(g, 405, 439, 108, 24, "Set VIP link", (*) => SetSelectedVip(), rc)
    AddMiniButton(g, 521, 439, 92, 24, "Clear VIP", (*) => ClearSelectedVip(), rc)
    AddMiniButton(g, 621, 439, 122, 24, "Launch / Bind", (*) => LaunchSelectedAccount(), rc)
    AddMiniButton(g, 751, 439, 127, 24, "Pick window", (*) => PickWindowForSelected(), rc)

    ; Reconnect Log Card
    TrackCtrl(rc, g.Add("Text", "x176 y491 w715 h160 +Disabled Background121215"))
    for e in AddBorderRect(g, 175, 490, 717, 162, "26262A")
        TrackCtrl(rc, e)
    g.SetFont("s8 Bold cA1A1AA", "Segoe UI")
    TrackCtrl(rc, g.Add("Text", "x189 y499 w240 h18 +0x200 Background121215", "SESSION GUARD LOG"))
    AddMiniButton(g, 742, 498, 54, 22, "Clear", (*) => ClearReconnectLogView(), rc)
    AddMiniButton(g, 802, 498, 76, 22, "Open Logs", (*) => OpenLogsFolder(), rc)
    TrackCtrl(rc, g.Add("Text", "x189 y523 w689 h1 Background222226"))

    recRe := g.Add("Custom", "ClassRichEdit50W x186 y529 w695 h116 +0x200844 -E0x200")
    TrackCtrl(rc, recRe)
    Ui.recLogHwnd := recRe.Hwnd
    SendMessage(0x0443, 0, 0x00151212, recRe.Hwnd)
    SendMessage(0x00D3, 3, (6 << 16) | 6, recRe.Hwnd)
    try DllCall("uxtheme\SetWindowTheme", "ptr", recRe.Hwnd, "str", "DarkMode_Explorer", "ptr", 0)
    SetRichEditFormat(recRe.Hwnd, 0x00F5F4F4)

    for c in rc
        c.Visible := false

    ; --- Page: Future Macro Placeholder ---
    ft := Ui.pageFuture
    TrackCtrl(ft, g.Add("Text", "x176 y23 w715 h628 +Disabled Background121215"))
    for e in AddBorderRect(g, 175, 22, 717, 630, "26262A")
        TrackCtrl(ft, e)
    g.SetFont("s15 Bold cFFFFFF", "Segoe UI")
    TrackCtrl(ft, g.Add("Text", "x200 y240 w667 h30 +Center Background121215", "FUTURE MACRO SLOT"))
    g.SetFont("s9 Norm c71717A", "Segoe UI")
    TrackCtrl(ft, g.Add("Text", "x200 y276 w667 h22 +Center Background121215", "Ready for additional macro modules in App.ahk"))
    g.SetFont("s8 Norm c52525B", "Segoe UI")
    TrackCtrl(ft, g.Add("Text", "x200 y304 w667 h18 +Center Background121215", "Select Present Delivery in the sidebar to return."))
    for c in ft
        c.Visible := false

    g.OnEvent("Close", (*) => ForceCloseAction("GUI window closed"))
    LoadExistingLogToGui()
    RefreshReconnectList(true)
    LoadReconnectLogIncremental(true)
    LoadBakeryLogIncremental(true)
    LoadStockingsLogIncremental(true)
    SwitchMacro(Ui.activeMacro, true)
    SetTimer RefreshReconnectUi, 1000
    SetTimer ResolveAccountNamesOnStartup, -2000
    g.Show(uiState.hasPos ? Format("x{} y{} w910 h670", uiState.x, uiState.y) : "w910 h670")
}

LoadUiState() {
    path := IniPath()
    savedMacro := IniRead(path, "ui", "ActiveMacro", "present_delivery")
    validMacro := "present_delivery"
    for m in MacroDefs() {
        if (m.active && m.id = savedMacro) {
            validMacro := m.id
            break
        }
    }
    sx := IniRead(path, "ui", "WindowX", "")
    sy := IniRead(path, "ui", "WindowY", "")
    hasPos := false, wx := 0, wy := 0
    if (IsNumber(sx) && IsNumber(sy)) {
        wx := Round(Number(sx)), wy := Round(Number(sy))
        vx := SysGet(76), vy := SysGet(77), vw := SysGet(78), vh := SysGet(79)
        if (wx >= vx - 40 && wx <= vx + vw - 120 && wy >= vy - 10 && wy <= vy + vh - 80)
            hasPos := true
    }
    return {activeMacro: validMacro, hasPos: hasPos, x: wx, y: wy}
}

SaveUiState() {
    global Ui
    try {
        path := IniPath()
        SplitPath path, , &cfgDir
        EnsureDir(cfgDir)
        if IsObject(Ui) {
            if (Ui.HasOwnProp("activeMacro") && Ui.activeMacro != "")
                IniWrite Ui.activeMacro, path, "ui", "ActiveMacro"
            if (Ui.HasOwnProp("win") && IsObject(Ui.win)) {
                hwnd := Ui.win.Hwnd
                if (hwnd && DllCall("IsWindow", "ptr", hwnd) && WinGetMinMax(hwnd) = 0) {
                    WinGetPos &wx, &wy, , , hwnd
                    IniWrite wx, path, "ui", "WindowX"
                    IniWrite wy, path, "ui", "WindowY"
                }
            }
        }
    }
}

OnNavClick(ctrl, id) {
    ctrl.OnEvent("Click", (*) => SwitchMacro(id))
}

SwitchMacro(id, force := false) {
    if (!force && id = Ui.activeMacro)
        return
    Ui.activeMacro := id
    for mid, item in Ui.navItems {
        isSel := (mid = id)
        bg := isSel ? "18181D" : "0D0D10"
        item.bar.Visible := isSel
        item.bg.Opt("Background" bg)
        item.title.SetFont("s9 " (isSel ? "Bold" : "Norm"))
        item.title.Opt("Background" bg " c" (item.active ? (isSel ? "FFFFFF" : "A1A1AA") : (isSel ? "FFFFFF" : "52525B")))
        item.sub.Opt("Background" bg " c" (item.active ? "71717A" : "52525B"))
        item.bg.Redraw()
        item.title.Redraw()
        item.sub.Redraw()
        if isSel
            item.bar.Redraw()
    }
    showPd := (id = "present_delivery")
    showBk := (id = "bakery")
    showSk := (id = "stockings")
    showRc := (id = "session_guard")
    showFt := (!showPd && !showBk && !showSk && !showRc)
    for c in Ui.pagePd
        c.Visible := showPd
    for c in Ui.pageBakery
        c.Visible := showBk
    for c in Ui.pageStockings
        c.Visible := showSk
    for c in Ui.pageReconnect
        c.Visible := showRc
    for c in Ui.pageFuture
        c.Visible := showFt
    if showBk
        LoadBakeryLogIncremental(false)
    if showSk
        LoadStockingsLogIncremental(false)
    if showRc {
        RefreshReconnectList(false)
        LoadReconnectLogIncremental(false)
    }
    if !force {
        SaveUiState()
        if !Ui.capturing
            ApplyKeybinds()
    }
}

AddBorderRect(g, x, y, w, h, color) {
    bg := "Background" color
    return [
        g.Add("Text", Format("x{} y{} w{} h1 {}", x, y, w, bg)),
        g.Add("Text", Format("x{} y{} w{} h1 {}", x, y + h - 1, w, bg)),
        g.Add("Text", Format("x{} y{} w1 h{} {}", x, y + 1, h - 2, bg)),
        g.Add("Text", Format("x{} y{} w1 h{} {}", x + w - 1, y + 1, h - 2, bg))
    ]
}

SetBorderColor(edges, color) {
    bg := "Background" color
    for e in edges {
        e.Opt(bg)
        e.Redraw()
    }
}

AddFlatButton(g, x, y, w, h, text, isPrimary, handler, track := 0) {
    bgOuter := isPrimary ? "FFFFFF" : "2E2E34"
    bgInner := isPrimary ? "FFFFFF" : "18181B"
    fg := isPrimary ? "0A0A0C" : "F4F4F5"
    edges := AddBorderRect(g, x, y, w, h, bgOuter)
    g.SetFont("s9 " (isPrimary ? "Bold" : "Norm") " c" fg, "Segoe UI")
    lbl := g.Add("Text", Format("x{} y{} w{} h{} +0x200 +Center Background{}", x + 1, y + 1, w - 2, h - 2, bgInner), text)
    lbl.OnEvent("Click", handler)
    if IsObject(track) {
        for e in edges
            track.Push(e)
        track.Push(lbl)
    }
    return lbl
}

AddMiniButton(g, x, y, w, h, text, handler, track := 0) {
    edges := AddBorderRect(g, x, y, w, h, "2E2E34")
    g.SetFont("s7 Norm cD4D4D8", "Segoe UI")
    lbl := g.Add("Text", Format("x{} y{} w{} h{} +0x200 +Center Background18181B", x + 1, y + 1, w - 2, h - 2), text)
    lbl.OnEvent("Click", handler)
    if IsObject(track) {
        for e in edges
            track.Push(e)
        track.Push(lbl)
    }
    return lbl
}

AddToggleButton(g, x, y, w, h, label, isOn, handler, track := 0) {
    edges := AddBorderRect(g, x, y, w, h, isOn ? "FFFFFF" : "303036")
    g.SetFont("s8 " (isOn ? "Bold" : "Norm") " c" (isOn ? "0A0A0C" : "A1A1AA"), "Segoe UI")
    lbl := g.Add("Text", Format("x{} y{} w{} h{} +0x200 +Center Background{}", x + 1, y + 1, w - 2, h - 2, isOn ? "FFFFFF" : "18181B"), label ":  " (isOn ? "ON" : "OFF"))
    lbl.OnEvent("Click", handler)
    if IsObject(track) {
        for e in edges
            track.Push(e)
        track.Push(lbl)
    }
    return {edges: edges, label: lbl, title: label}
}

UpdateToggleButton(btn, isOn) {
    SetBorderColor(btn.edges, isOn ? "FFFFFF" : "303036")
    btn.label.Opt("Background" (isOn ? "FFFFFF" : "18181B") " c" (isOn ? "0A0A0C" : "A1A1AA"))
    btn.label.SetFont("s8 " (isOn ? "Bold" : "Norm"))
    btn.label.Value := btn.title ":  " (isOn ? "ON" : "OFF")
    btn.label.Redraw()
}

AddKeyBadge(g, x, y, w, h, text, def, track := 0) {
    edges := AddBorderRect(g, x, y, w, h, "303036")
    g.SetFont("s8 Bold cFFFFFF", "Consolas")
    lbl := g.Add("Text", Format("x{} y{} w{} h{} +0x200 +Center Background1A1A1E", x + 1, y + 1, w - 2, h - 2), text)
    field := def.field
    lbl.OnEvent("Click", (*) => CaptureKeybind(field))
    if IsObject(track) {
        for e in edges
            track.Push(e)
        track.Push(lbl)
    }
    return {edges: edges, label: lbl}
}

CalibrateHintText() {
    if (KeyMods(Cfg.keyCalibrate) = "")
        return "Ctrl+" FormatKeyLabel(Cfg.keyCalibrate) " = Auto-Calibrate now"
    return FormatKeyLabel(Cfg.keyCalibrate) " = Reset cal for next Start"
}

CalibrateSubText() {
    return FormatKeyLabel(Cfg.keyCalibrate) " resets cal for next " FormatKeyLabel(Cfg.keyStart)
}

ChangePdIdleMode() {
    if !(IsObject(Ui) && IsObject(Ui.pdIdleDdl))
        return
    mode := NormalizeIdleMode(Ui.pdIdleDdl.Text)
    Cfg.idleMode := mode
    IniWrite mode, IniPath(), "idle", "Mode"
    desc := (mode = "snow") ? "Snow (farm snow between runs)"
        : (mode = "egg_minigame") ? "Egg + Minigame (minigame egg every 3h at :04-:45, then presents)"
        : "Egg (auto-hatch between runs)"
    LogLine("Idle Mode set to: " desc ".")
}

ToggleTraceOcrFail() {
    Cfg.traceOcrFail := Cfg.traceOcrFail ? 0 : 1
    IniWrite Cfg.traceOcrFail, IniPath(), "debug", "TraceOcrFail"
    UpdateToggleButton(Ui.btnOcrFail, Cfg.traceOcrFail)
    LogLine("OCR Fail Captures: " (Cfg.traceOcrFail ? "ON" : "OFF"))
}

RefreshKeybindUi() {
    if !(IsObject(Ui) && IsObject(Ui.win))
        return
    for def in KeybindDefs() {
        if Ui.bindBtns.Has(def.field) {
            badge := Ui.bindBtns[def.field]
            badge.label.Value := FormatKeyLabel(Cfg.%def.field%)
            SetBorderColor(badge.edges, "303036")
            badge.label.Opt("Background1A1A1E cFFFFFF")
        }
    }
    if Ui.actionBtns.Has("start")
        Ui.actionBtns["start"].Value := "Start  [" FormatKeyLabel(Cfg.keyStart) "]"
    if Ui.actionBtns.Has("pause")
        Ui.actionBtns["pause"].Value := "Pause  [" FormatKeyLabel(Cfg.keyPause) "]"
    if Ui.actionBtns.Has("stop")
        Ui.actionBtns["stop"].Value := "Stop  [" FormatKeyLabel(Cfg.keyStop) "]"
    if Ui.actionBtns.Has("cal")
        Ui.actionBtns["cal"].Value := "Calibrate  [" FormatKeyLabel(Cfg.keyCalibrate) "]"
    if Ui.actionBtns.Has("close")
        Ui.actionBtns["close"].Value := "Close  [" FormatKeyLabel(Cfg.keyClose) "]"
    if IsObject(Ui.calHint)
        Ui.calHint.Value := CalibrateHintText()
    if (Ui.HasOwnProp("calSub") && IsObject(Ui.calSub))
        Ui.calSub.Value := CalibrateSubText()
}

UpdateGuiStatus(state) {
    if !(IsObject(Ui) && IsObject(Ui.statusDot) && IsObject(Ui.statusText))
        return
    try {
        if (state = "running") {
            Ui.statusDot.Opt("cFFFFFF")
            Ui.statusText.Opt("cFFFFFF")
            Ui.statusText.Value := "RUNNING"
        } else if (state = "paused") {
            Ui.statusDot.Opt("cA1A1AA")
            Ui.statusText.Opt("cE4E4E7")
            Ui.statusText.Value := "PAUSED"
        } else if (state = "error") {
            Ui.statusDot.Opt("cFF4D4D")
            Ui.statusText.Opt("cFF4D4D")
            Ui.statusText.Value := "ERROR"
        } else {
            Ui.statusDot.Opt("c71717A")
            Ui.statusText.Opt("cE4E4E7")
            Ui.statusText.Value := "READY"
        }
    }
}

; --- Colored RichEdit Logging ---

IsErrorLogMsg(msg) {
    if (SubStr(msg, 1, 6) = "TRACE ")
        return false
    return RegExMatch(msg, "i)(^STOPPED:|^ERROR\b|Run error|failed|WARNING:|delivered=no|keeps failing|timed out|lost focus|cannot read|Could not|not equipped|not found|Keybind conflict|Failed to bind|Disconnected detected|Invalid VIP)") > 0
}

SetRichEditFormat(hwnd, colorBgr) {
    cf := Buffer(92, 0)
    NumPut("uint", 92, cf, 0)
    NumPut("uint", 0xE0000000, cf, 4) ; CFM_COLOR | CFM_FACE | CFM_SIZE
    NumPut("uint", 0, cf, 8)
    NumPut("int", 180, cf, 12)        ; 9pt Consolas
    NumPut("uint", colorBgr, cf, 20)
    StrPut("Consolas", cf.Ptr + 26, 32, "UTF-16")
    SendMessage(0x0444, 1, cf.Ptr, hwnd)
}

AppendColoredRun(hwnd, text, colorBgr) {
    cr := Buffer(8, 0)
    NumPut("int", -1, "int", -1, cr)
    SendMessage(0x0437, 0, cr.Ptr, hwnd)
    SetRichEditFormat(hwnd, colorBgr)
    SendMessage(0x00C2, 0, StrPtr(text), hwnd)
}

GuiAppendLog(timeStr, msg) {
    if !(IsObject(Ui) && Ui.logHwnd)
        return
    try {
        hwnd := Ui.logHwnd
        lineCount := SendMessage(0x00BA, 0, 0, hwnd)
        if (lineCount > 600) {
            cutPos := SendMessage(0x00BB, 200, 0, hwnd)
            if (cutPos > 0) {
                crTrim := Buffer(8, 0)
                NumPut("int", 0, "int", cutPos, crTrim)
                SendMessage(0x0437, 0, crTrim.Ptr, hwnd)
                SendMessage(0x00C2, 0, StrPtr(""), hwnd)
            }
        }
        msgColor := IsErrorLogMsg(msg) ? 0x004D4DFF : (SubStr(msg, 1, 6) = "TRACE " ? 0x00887E7E : 0x00F5F4F4)
        AppendColoredRun(hwnd, timeStr "  ", 0x00776E6E)
        AppendColoredRun(hwnd, msg "`r`n", msgColor)
        SendMessage(0x0115, 7, 0, hwnd)
    }
}

GuiClearLog() {
    if !(IsObject(Ui) && Ui.logHwnd)
        return
    try {
        crAll := Buffer(8, 0)
        NumPut("int", 0, "int", -1, crAll)
        SendMessage(0x0437, 0, crAll.Ptr, Ui.logHwnd)
        SendMessage(0x00C2, 0, StrPtr(""), Ui.logHwnd)
    }
}

ClearLogView() {
    GuiClearLog()
    if !St.busy
        ResetLog()
}

OpenLogsFolder() {
    dir := A_ScriptDir "\lib\logs"
    EnsureDir(dir)
    try Run 'explorer.exe "' dir '"'
}

LoadExistingLogToGui() {
    if !(IsObject(Ui) && Ui.logHwnd)
        return
    path := LogPath()
    if !FileExist(path)
        return
    try {
        raw := FileRead(path, "UTF-8")
        if (raw = "")
            return
        lines := StrSplit(StrReplace(raw, "`r`n", "`n"), "`n")
        startIdx := Max(1, lines.Length - 300)
        hwnd := Ui.logHwnd
        SendMessage(0x000B, 0, 0, hwnd)
        Loop lines.Length - startIdx + 1 {
            ln := lines[startIdx + A_Index - 1]
            if (ln = "")
                continue
            if RegExMatch(ln, "^(\d{2}:\d{2}:\d{2})\s{2}(.*)$", &m) {
                msgColor := IsErrorLogMsg(m[2]) ? 0x004D4DFF : (SubStr(m[2], 1, 6) = "TRACE " ? 0x00887E7E : 0x00F5F4F4)
                AppendColoredRun(hwnd, m[1] "  ", 0x00776E6E)
                AppendColoredRun(hwnd, m[2] "`r`n", msgColor)
            } else {
                msgColor := IsErrorLogMsg(ln) ? 0x004D4DFF : 0x00F5F4F4
                AppendColoredRun(hwnd, ln "`r`n", msgColor)
            }
        }
        SendMessage(0x000B, 1, 0, hwnd)
        DllCall("user32\InvalidateRect", "ptr", hwnd, "ptr", 0, "int", 1)
        SendMessage(0x0115, 7, 0, hwnd)
    }
}

; --- Dynamic Keybind Registration & Capture ---

DisableActionHotkeys() {
    if !IsObject(Ui)
        return
    for spec in Ui.hotkeySpecs {
        try Hotkey spec, "Off"
    }
    Ui.hotkeySpecs := []
}

RegisterOneHotkey(spec, handler) {
    try {
        Hotkey spec, handler, "On"
        Ui.hotkeySpecs.Push(spec)
        return true
    } catch Error as e {
        LogLine("Failed to bind hotkey '" spec "': " e.Message)
        return false
    }
}

BakeryKeybindDefs() {
    return [
        {field: "keyStart",    ini: "StartKey",    label: "Start",       def: "F1", allowMods: true},
        {field: "keyPause",    ini: "PauseKey",    label: "Pause",       def: "F8", allowMods: true},
        {field: "keyStop",     ini: "StopKey",     label: "Stop",        def: "F2", allowMods: true},
        {field: "keyClose",    ini: "CloseKey",    label: "Force Close", def: "F3", allowMods: true},
        {field: "keyReload",   ini: "ReloadKey",   label: "Reload",      def: "F5", allowMods: true},
        {field: "keySaveCoin", ini: "SaveCoinKey", label: "Save Coin",   def: "F6", allowMods: true}
    ]
}

LoadBakeryKeybinds() {
    if !IsObject(Ui.bakKeys)
        Ui.bakKeys := {}
    path := IniPath()
    for def in BakeryKeybindDefs() {
        val := IniRead(path, "bakery_keybinds", def.ini, "`n")
        if (val = "`n") {
            val := def.def
            try IniWrite val, path, "bakery_keybinds", def.ini
        }
        Ui.bakKeys.%def.field% := val
    }
}

AddBakeryKeyBadge(g, x, y, w, h, text, def, track := 0) {
    edges := AddBorderRect(g, x, y, w, h, "303036")
    g.SetFont("s8 Bold cFFFFFF", "Consolas")
    lbl := g.Add("Text", Format("x{} y{} w{} h{} +0x200 +Center Background1A1A1E", x + 1, y + 1, w - 2, h - 2), text)
    field := def.field
    lbl.OnEvent("Click", (*) => CaptureBakeryKeybind(field))
    if IsObject(track) {
        for e in edges
            track.Push(e)
        track.Push(lbl)
    }
    return {edges: edges, label: lbl}
}

RefreshBakeryKeybindUi() {
    if !(IsObject(Ui) && IsObject(Ui.win) && IsObject(Ui.bakKeys))
        return
    for def in BakeryKeybindDefs() {
        if Ui.bakBindBtns.Has(def.field) {
            badge := Ui.bakBindBtns[def.field]
            badge.label.Value := FormatKeyLabel(Ui.bakKeys.%def.field%)
            SetBorderColor(badge.edges, "303036")
            badge.label.Opt("Background1A1A1E cFFFFFF")
        }
    }
    if Ui.bakActionBtns.Has("start")
        Ui.bakActionBtns["start"].Value := "Start  [" FormatKeyLabel(Ui.bakKeys.keyStart) "]"
    if Ui.bakActionBtns.Has("pause")
        Ui.bakActionBtns["pause"].Value := "Pause  [" FormatKeyLabel(Ui.bakKeys.keyPause) "]"
    if Ui.bakActionBtns.Has("stop")
        Ui.bakActionBtns["stop"].Value := "Stop  [" FormatKeyLabel(Ui.bakKeys.keyStop) "]"
    if Ui.bakActionBtns.Has("saveCoin")
        Ui.bakActionBtns["saveCoin"].Value := "Save Coin  [" FormatKeyLabel(Ui.bakKeys.keySaveCoin) "]"
}

CaptureBakeryKeybind(field) {
    if Ui.capturing
        return
    if ScriptRunner.IsRunning("bakery") {
        Ui.win.Opt("+OwnDialogs")
        MsgBox "Stop Bakery before changing its keybinds."
        return
    }
    targetDef := ""
    for def in BakeryKeybindDefs() {
        if (def.field = field) {
            targetDef := def
            break
        }
    }
    if !IsObject(targetDef)
        return

    Ui.capturing := true
    badge := Ui.bakBindBtns[field]
    SetBorderColor(badge.edges, "FFFFFF")
    badge.label.Opt("BackgroundFFFFFF c0A0A0C")
    badge.label.Value := "Press key..."
    DisableActionHotkeys()

    ih := InputHook("L0 T8")
    ih.KeyOpt("{All}", "E")
    ih.KeyOpt("{LControl}{RControl}{LAlt}{RAlt}{LShift}{RShift}{LWin}{RWin}", "-E")
    ih.Start()
    ih.Wait()
    endKey := ih.EndKey

    Ui.capturing := false
    if (endKey = "" || endKey = "Escape") {
        ApplyKeybinds()
        return
    }

    mods := ""
    if (targetDef.allowMods) {
        if GetKeyState("Ctrl", "P")
            mods .= "^"
        if GetKeyState("Alt", "P")
            mods .= "!"
        if GetKeyState("Shift", "P")
            mods .= "+"
    }
    newSpec := mods endKey

    normNew := NormalizeHotkeySpec(newSpec)
    for def in BakeryKeybindDefs() {
        if (def.field = field)
            continue
        if (NormalizeHotkeySpec(Ui.bakKeys.%def.field%) = normNew) {
            AppendBakeryLogLine(FormatTime(, "HH:mm:ss"), "Keybind conflict: '" FormatKeyLabel(newSpec) "' is already bound to " def.label ".")
            ApplyKeybinds()
            return
        }
    }

    Ui.bakKeys.%field% := newSpec
    IniWrite newSpec, IniPath(), "bakery_keybinds", targetDef.ini
    AppendBakeryLogLine(FormatTime(, "HH:mm:ss"), "Keybind saved: " targetDef.label " = " FormatKeyLabel(newSpec))
    ApplyKeybinds()
}

ResetBakeryKeybindsToDefault() {
    if ScriptRunner.IsRunning("bakery") {
        Ui.win.Opt("+OwnDialogs")
        MsgBox "Stop Bakery before resetting its keybinds."
        return
    }
    for def in BakeryKeybindDefs() {
        Ui.bakKeys.%def.field% := def.def
        IniWrite def.def, IniPath(), "bakery_keybinds", def.ini
    }
    AppendBakeryLogLine(FormatTime(, "HH:mm:ss"), "Bakery keybinds reset to defaults.")
    ApplyKeybinds()
}

ApplyKeybinds() {
    DisableActionHotkeys()
    if !IsObject(Ui.bakKeys)
        LoadBakeryKeybinds()
    if !IsObject(Ui.stkKeys)
        LoadStockingsKeybinds()
    used := Map()

    if (Ui.activeMacro = "bakery") {
        bk := Ui.bakKeys
        defs := [
            {spec: bk.keyStart,    star: false, fn: (*) => StartBakeryFromGui(),                              label: "Start"},
            {spec: bk.keyPause,    star: true,  fn: (*) => TogglePauseBakeryFromGui(),                        label: "Pause"},
            {spec: bk.keyStop,     star: true,  fn: (*) => StopBakeryFromGui(),                               label: "Stop"},
            {spec: bk.keyClose,    star: true,  fn: (*) => ForceCloseAction(FormatKeyLabel(bk.keyClose)),     label: "Force Close"},
            {spec: bk.keyReload,   star: false, fn: (*) => ReloadScriptAction(),                              label: "Reload"},
            {spec: bk.keySaveCoin, star: false, fn: (*) => SaveBakeryCoinBtn(),                               label: "Save Coin"}
        ]
    } else if (Ui.activeMacro = "stockings") {
        sk := Ui.stkKeys
        defs := [
            {spec: sk.keyStart,  star: false, fn: (*) => StartStockingsFromGui(),                           label: "Start"},
            {spec: sk.keyPause,  star: true,  fn: (*) => TogglePauseStockingsFromGui(),                     label: "Pause"},
            {spec: sk.keyStop,   star: true,  fn: (*) => StopStockingsFromGui(),                            label: "Stop"},
            {spec: sk.keyClose,  star: true,  fn: (*) => ForceCloseAction(FormatKeyLabel(sk.keyClose)),     label: "Force Close"},
            {spec: sk.keyReload, star: false, fn: (*) => ReloadScriptAction(),                              label: "Reload"}
        ]
    } else if (Ui.activeMacro = "present_delivery") {
        defs := [
            {spec: Cfg.keyStart,     star: false, fn: (*) => Guarded(HourlyRun),                             label: "Start"},
            {spec: Cfg.keyStop,      star: true,  fn: (*) => StopRunAction(),                                label: "Stop"},
            {spec: Cfg.keyClose,     star: true,  fn: (*) => ForceCloseAction(FormatKeyLabel(Cfg.keyClose)), label: "Force Close"},
            {spec: Cfg.keyCalibrate, star: false, fn: (*) => ResetCalibration(),                             label: "Calibrate"},
            {spec: Cfg.keyReload,    star: false, fn: (*) => ReloadScriptAction(),                           label: "Reload"},
            {spec: Cfg.keySaveTp,    star: false, fn: (*) => SaveTeleportButton(),                           label: "Save TP"},
            {spec: Cfg.keyPause,     star: true,  fn: (*) => TogglePause(),                                  label: "Pause"}
        ]
    } else {
        defs := [
            {spec: Cfg.keyClose,  star: true,  fn: (*) => ForceCloseAction(FormatKeyLabel(Cfg.keyClose)), label: "Force Close"},
            {spec: Cfg.keyReload, star: false, fn: (*) => ReloadScriptAction(),                           label: "Reload"}
        ]
    }

    for d in defs {
        key := BaseKeyName(d.spec)
        mods := KeyMods(d.spec)
        if (key = "")
            continue
        norm := NormalizeHotkeySpec(d.spec)
        if used.Has(norm) {
            LogLine("Keybind conflict: '" FormatKeyLabel(d.spec) "' is assigned to both " used[norm] " and " d.label ".")
            continue
        }
        used[norm] := d.label
        hk := "$" (d.star && mods = "" ? "*" : "") mods key
        RegisterOneHotkey(hk, d.fn)
    }

    ; Ctrl+<CalibrateKey> runs Auto-Calibrate and F7 runs Idle Test (Egg, Snow, or Egg + Minigame) on Present Delivery tab
    if (Ui.activeMacro = "present_delivery") {
        calKey := BaseKeyName(Cfg.keyCalibrate)
        if (calKey != "" && KeyMods(Cfg.keyCalibrate) = "") {
            autoNorm := NormalizeHotkeySpec("^" calKey)
            if !used.Has(autoNorm) {
                used[autoNorm] := "Auto-Calibrate"
                RegisterOneHotkey("$^" calKey, (*) => Guarded(() => AutoCalibrateSpeed(true)))
            }
        }
        eggTestNorm := NormalizeHotkeySpec("F7")
        if !used.Has(eggTestNorm) {
            used[eggTestNorm] := "Egg Test"
            RegisterOneHotkey("$F7", (*) => Guarded(TestEgg))
        }
    }

    RefreshKeybindUi()
    RefreshBakeryKeybindUi()
    RefreshStockingsKeybindUi()
}

CaptureKeybind(field) {
    if Ui.capturing
        return
    if St.busy {
        Note("Stop the run (" FormatKeyLabel(Cfg.keyStop) ") before changing keybinds.")
        return
    }
    targetDef := ""
    for def in KeybindDefs() {
        if (def.field = field) {
            targetDef := def
            break
        }
    }
    if !IsObject(targetDef)
        return

    Ui.capturing := true
    badge := Ui.bindBtns[field]
    SetBorderColor(badge.edges, "FFFFFF")
    badge.label.Opt("BackgroundFFFFFF c0A0A0C")
    badge.label.Value := "Press key..."
    DisableActionHotkeys()

    ih := InputHook("L0 T8")
    ih.KeyOpt("{All}", "E")
    ih.KeyOpt("{LControl}{RControl}{LAlt}{RAlt}{LShift}{RShift}{LWin}{RWin}", "-E")
    ih.Start()
    ih.Wait()
    endKey := ih.EndKey

    Ui.capturing := false
    if (endKey = "" || endKey = "Escape") {
        ApplyKeybinds()
        return
    }

    mods := ""
    if (targetDef.allowMods) {
        if GetKeyState("Ctrl", "P")
            mods .= "^"
        if GetKeyState("Alt", "P")
            mods .= "!"
        if GetKeyState("Shift", "P")
            mods .= "+"
    }
    newSpec := mods endKey

    if !targetDef.isAxe {
        normNew := NormalizeHotkeySpec(newSpec)
        for def in KeybindDefs() {
            if (def.isAxe || def.field = field)
                continue
            if (NormalizeHotkeySpec(Cfg.%def.field%) = normNew) {
                LogLine("Keybind conflict: '" FormatKeyLabel(newSpec) "' is already bound to " def.label ".")
                ApplyKeybinds()
                return
            }
        }
    }

    Cfg.%field% := newSpec
    IniWrite newSpec, IniPath(), "keybinds", targetDef.ini
    LogLine("Keybind saved: " targetDef.label " = " FormatKeyLabel(newSpec))
    ApplyKeybinds()
}

ResetKeybindsToDefault() {
    if St.busy {
        Note("Stop the run (" FormatKeyLabel(Cfg.keyStop) ") before resetting keybinds.")
        return
    }
    for def in KeybindDefs() {
        Cfg.%def.field% := def.def
        IniWrite def.def, IniPath(), "keybinds", def.ini
    }
    LogLine("Keybinds reset to defaults.")
    ApplyKeybinds()
}

WebhookStatusText() {
    return Webhook.HasSaved() ? "Saved on this PC, alerts go to your Discord channel" : "None saved, no Discord alerts"
}

SetWebhookFromGui() {
    Ui.win.Opt("+OwnDialogs")
    Webhook.Setup()
    Ui.webhookText.Value := WebhookStatusText()
}

TestWebhookFromGui() {
    Ui.win.Opt("+OwnDialogs")
    Webhook.Test()
}

ClearWebhookFromGui() {
    Ui.win.Opt("+OwnDialogs")
    Webhook.Clear()
    Ui.webhookText.Value := WebhookStatusText()
}

CheckUpdatesFromGui() {
    Updater.Check(true)
}

; ============================================================================
;  Multi-Account Reconnect UI & Process Controls
; ============================================================================

StartReconnectFromGui() {
    scriptPath := A_ScriptDir "\lib\scripts\SessionGuard.ahk"
    if ScriptRunner.Start("session_guard", scriptPath)
        RefreshReconnectUi()
}

StopReconnectFromGui() {
    ScriptRunner.Stop("session_guard")
    RefreshReconnectUi()
}

KeepAliveNowFromGui() {
    if !ScriptRunner.IsRunning("session_guard") {
        Ui.win.Opt("+OwnDialogs")
        MsgBox "Start Session Guard first to run a keep-alive sweep."
        return
    }
    if ScriptRunner.AreMacrosBusy("session_guard") {
        Ui.win.Opt("+OwnDialogs")
        if (MsgBox("A macro is currently busy sending inputs. Send keep-alive inputs anyway?", "Macro Busy", "YesNo Icon!") != "Yes")
            return
    }
    ScriptRunner.RequestKeepAlive()
    AppendReconnectLogLine(FormatTime(, "HH:mm:ss"), "Manual keep-alive sweep requested.")
}

GetSelectedAccountId() {
    return Ui.recSelId
}

OnReconnectRowSelect(lv, row, selected) {
    if !selected || !row
        return
    accts := ReconnectAccounts.List()
    if (row >= 1 && row <= accts.Length) {
        Ui.recSelId := accts[row].id
        RefreshSelectedAccountControls(accts[row])
    }
}

GetLiveAccountWindowText(acct) {
    if !acct.boundHwnd
        return "Unbound"
    try {
        if ScriptRunner.IsRobloxProcessHwnd(acct.boundHwnd)
            return "HWND " acct.boundHwnd " (PID " WinGetPID("ahk_id " acct.boundHwnd) ")"
    }
    return "Closed"
}

GetLiveAccountStatus(acct, recRunning) {
    if !acct.enabled
        return "Disabled"
    if !recRunning
        return "Idle"
    try return IniRead(ScriptRunner.GuardStatePath, "accounts", acct.id, "Waiting")
    return "Waiting"
}

RefreshReconnectList(rebuild := false) {
    if !IsObject(Ui.recLv)
        return
    lv := Ui.recLv
    accts := ReconnectAccounts.List()
    recRunning := ScriptRunner.IsRunning("session_guard")

    if (rebuild || lv.GetCount() != accts.Length) {
        lv.Opt("-Redraw")
        lv.Delete()
        selRow := 0
        for idx, acct in accts {
            stTxt := GetLiveAccountStatus(acct, recRunning)
            winTxt := GetLiveAccountWindowText(acct)
            lv.Add("", acct.name, stTxt, acct.hasCookie ? "Saved" : "None", acct.hasVip ? "Set" : "None", acct.rejoinOn276 ? "ON" : "OFF", acct.useForPD ? "Yes" : "", winTxt)
            if (acct.id = Ui.recSelId)
                selRow := idx
        }
        if (!selRow && accts.Length) {
            selRow := 1
            Ui.recSelId := accts[1].id
        } else if !accts.Length {
            Ui.recSelId := ""
        }
        if selRow
            lv.Modify(selRow, "Select Focus")
        lv.Opt("+Redraw")
    } else {
        for idx, acct in accts {
            stTxt := GetLiveAccountStatus(acct, recRunning)
            winTxt := GetLiveAccountWindowText(acct)
            vals := [acct.name, stTxt, acct.hasCookie ? "Saved" : "None", acct.hasVip ? "Set" : "None", acct.rejoinOn276 ? "ON" : "OFF", acct.useForPD ? "Yes" : "", winTxt]
            Loop vals.Length {
                cur := lv.GetText(idx, A_Index)
                if (cur != vals[A_Index])
                    lv.Modify(idx, "Col" A_Index, vals[A_Index])
            }
        }
    }

    selAcct := 0
    for acct in accts {
        if (acct.id = Ui.recSelId) {
            selAcct := acct
            break
        }
    }
    RefreshSelectedAccountControls(selAcct)
}

RefreshSelectedAccountControls(acct) {
    if !IsObject(Ui.recSelLabel)
        return
    if !acct {
        Ui.recSelLabel.Value := "SELECTED ACCOUNT:  (none — click + Add Account)"
        UpdateToggleButton(Ui.recBtnEnabled, false)
        UpdateToggleButton(Ui.recBtn276, false)
        UpdateToggleButton(Ui.recBtnPd, false)
        return
    }
    Ui.recSelLabel.Value := "SELECTED ACCOUNT:  " acct.name
    UpdateToggleButton(Ui.recBtnEnabled, acct.enabled)
    UpdateToggleButton(Ui.recBtn276, acct.rejoinOn276)
    UpdateToggleButton(Ui.recBtnPd, acct.useForPD)
}

AddReconnectAccount() {
    Ui.win.Opt("+OwnDialogs")
    nextNum := ReconnectAccounts.List().Length + 1
    box := InputBox("Enter a label for this account slot:", "Add Account", "w340 h130", "Account " nextNum)
    if (box.Result != "OK")
        return
    acct := ReconnectAccounts.Add(Trim(box.Value))
    Ui.recSelId := acct.id
    RefreshReconnectList(true)
    AppendReconnectLogLine(FormatTime(, "HH:mm:ss"), "Added account slot '" acct.name "'.")
}

RenameSelectedAccount() {
    acct := ReconnectAccounts.Get(GetSelectedAccountId())
    if !acct
        return
    Ui.win.Opt("+OwnDialogs")
    box := InputBox("New label for " acct.name ":", "Rename Account", "w340 h130", acct.name)
    if (box.Result != "OK" || Trim(box.Value) = "")
        return
    ReconnectAccounts.Rename(acct.id, box.Value)
    RefreshReconnectList(false)
}

RemoveSelectedAccount() {
    acct := ReconnectAccounts.Get(GetSelectedAccountId())
    if !acct
        return
    Ui.win.Opt("+OwnDialogs")
    if (MsgBox("Remove '" acct.name "' and delete its saved login & VIP link on this PC?", "Remove Account", "YesNo Icon!") != "Yes")
        return
    ReconnectAccounts.Remove(acct.id)
    Ui.recSelId := ""
    RefreshReconnectList(true)
}

ToggleSelectedEnabled() {
    acct := ReconnectAccounts.Get(GetSelectedAccountId())
    if !acct
        return
    ReconnectAccounts.SetEnabled(acct.id, !acct.enabled)
    RefreshReconnectList(false)
}

ToggleSelected276() {
    acct := ReconnectAccounts.Get(GetSelectedAccountId())
    if !acct
        return
    ReconnectAccounts.SetRejoin276(acct.id, !acct.rejoinOn276)
    AppendReconnectLogLine(FormatTime(, "HH:mm:ss"), "[" acct.name "] Rejoin on Error 276: " (!acct.rejoinOn276 ? "ON" : "OFF"))
    RefreshReconnectList(false)
}

ToggleSelectedPd() {
    acct := ReconnectAccounts.Get(GetSelectedAccountId())
    if !acct
        return
    ReconnectAccounts.SetUseForPD(acct.id, !acct.useForPD)
    RefreshReconnectList(false)
}

SetSelectedCookie() {
    acct := ReconnectAccounts.Get(GetSelectedAccountId())
    if !acct
        return
    Ui.win.Opt("+OwnDialogs")
    if ReconnectAccounts.SetupCookie(acct.id)
        RefreshReconnectList(false)
}

ForgetSelectedCookie() {
    acct := ReconnectAccounts.Get(GetSelectedAccountId())
    if !acct
        return
    Ui.win.Opt("+OwnDialogs")
    ReconnectAccounts.ForgetCookie(acct.id)
    RefreshReconnectList(false)
}

SetSelectedVip() {
    acct := ReconnectAccounts.Get(GetSelectedAccountId())
    if !acct
        return
    Ui.win.Opt("+OwnDialogs")
    if ReconnectAccounts.SetupVip(acct.id)
        AppendReconnectLogLine(FormatTime(, "HH:mm:ss"), "[" acct.name "] VIP link saved encrypted on this PC.")
    RefreshReconnectList(false)
}

ClearSelectedVip() {
    acct := ReconnectAccounts.Get(GetSelectedAccountId())
    if !acct
        return
    ReconnectAccounts.ClearVip(acct.id)
    AppendReconnectLogLine(FormatTime(, "HH:mm:ss"), "[" acct.name "] VIP link cleared.")
    RefreshReconnectList(false)
}

LaunchSelectedAccount() {
    acct := ReconnectAccounts.Get(GetSelectedAccountId())
    if !acct
        return
    res := ReconnectAccounts.Launch(acct.id)
    AppendReconnectLogLine(FormatTime(, "HH:mm:ss"), res.msg)
    if res.ok
        Ui.pendingLaunch := {id: acct.id, name: acct.name, existingPids: res.existingPids, deadline: A_TickCount + 45000}
}

PickWindowForSelected() {
    acct := ReconnectAccounts.Get(GetSelectedAccountId())
    if !acct || Ui.recPicking
        return
    Ui.recPicking := true
    ToolTip "Click the Roblox window for '" acct.name "' (Esc cancels)...", 10, 10
    try {
        while GetKeyState("LButton", "P")
            Sleep 20
        deadline := A_TickCount + 15000
        clickedHwnd := 0
        while (A_TickCount < deadline) {
            if GetKeyState("Escape", "P")
                break
            if GetKeyState("LButton", "P") {
                MouseGetPos , , &hit
                clickedHwnd := hit
                break
            }
            Sleep 25
        }
        ToolTip()
        if !clickedHwnd
            return
        try {
            if !ScriptRunner.IsRobloxProcessHwnd(clickedHwnd) {
                Ui.win.Opt("+OwnDialogs")
                MsgBox "That window is not Roblox (RobloxPlayerBeta*.exe)."
                return
            }
        } catch {
            return
        }
        ReconnectAccounts.SetBoundHwnd(acct.id, clickedHwnd)
        AppendReconnectLogLine(FormatTime(, "HH:mm:ss"), "[" acct.name "] Bound to Roblox window (HWND " clickedHwnd ").")
        RefreshReconnectList(false)
    } finally {
        ToolTip()
        Ui.recPicking := false
    }
}

PollPendingLaunch() {
    if !IsObject(Ui.pendingLaunch)
        return
    pl := Ui.pendingLaunch
    if (A_TickCount > pl.deadline) {
        AppendReconnectLogLine(FormatTime(, "HH:mm:ss"), "[" pl.name "] Launch wait timed out (no new Roblox window detected).")
        Ui.pendingLaunch := 0
        return
    }
    try {
        for hwnd in ScriptRunner.ListRobloxHwnds() {
            pid := WinGetPID("ahk_id " hwnd)
            if !pl.existingPids.Has(pid) {
                ReconnectAccounts.SetBoundHwnd(pl.id, hwnd)
                AppendReconnectLogLine(FormatTime(, "HH:mm:ss"), "[" pl.name "] Auto-bound launched window (HWND " hwnd ", PID " pid ").")
                Ui.pendingLaunch := 0
                RefreshReconnectList(false)
                return
            }
        }
    }
}

RefreshReconnectUi() {
    if !IsObject(Ui.win)
        return
    PollPendingLaunch()
    recRunning := ScriptRunner.IsRunning("session_guard")
    pdRunning := IsSet(St) && St.HasOwnProp("busy") && St.busy

    if (IsObject(Ui.recStatusDot) && IsObject(Ui.recStatusText)) {
        if recRunning {
            phase := "idle"
            try phase := IniRead(ScriptRunner.GuardStatePath, "status", "Phase", "idle")
            Ui.recStatusDot.Opt("cFFFFFF")
            Ui.recStatusText.Opt("cFFFFFF")
            Ui.recStatusText.Value := (phase = "keepalive" ? "KEEP-ALIVE" : (phase = "rejoining" ? "REJOINING" : (phase = "deferred" ? "WAITING" : "RUNNING")))
        } else {
            Ui.recStatusDot.Opt("c71717A")
            Ui.recStatusText.Opt("cE4E4E7")
            Ui.recStatusText.Value := "STOPPED"
        }
    }
    if (Ui.HasOwnProp("recKeepAliveInfo") && IsObject(Ui.recKeepAliveInfo)) {
        if recRunning {
            phase := "idle"
            try phase := IniRead(ScriptRunner.GuardStatePath, "status", "Phase", "idle")
            nextKa := ScriptRunner.NextKeepAliveUtc()
            rem := nextKa > 0 ? Max(0, nextKa - ScriptRunner.NowUtc()) : 0
            if (phase = "deferred")
                Ui.recKeepAliveInfo.Value := "Keep-alive deferred — waiting for busy macro to finish"
            else if (phase = "keepalive")
                Ui.recKeepAliveInfo.Value := "Sending keep-alive inputs across accounts..."
            else if (nextKa > 0)
                Ui.recKeepAliveInfo.Value := Format("Next keep-alive in {:02d}:{:02d}  ·  Keep Roblox windows visible for OCR", rem // 60, Mod(rem, 60))
            else
                Ui.recKeepAliveInfo.Value := "Keep-alive every 10m  ·  Keep Roblox windows visible for OCR"
        } else {
            Ui.recKeepAliveInfo.Value := "Keep-alive: every 10m (paused while macros are busy)"
        }
    }
    if Ui.navItems.Has("present_delivery")
        Ui.navItems["present_delivery"].sub.Value := pdRunning ? "● Running" : "Christmas Event"
    if Ui.navItems.Has("bakery")
        Ui.navItems["bakery"].sub.Value := ScriptRunner.IsRunning("bakery") ? "● Running" : "Cookie Macro"
    if Ui.navItems.Has("stockings")
        Ui.navItems["stockings"].sub.Value := ScriptRunner.IsRunning("stockings") ? "● Running" : "Frozen Stocking"
    if Ui.navItems.Has("session_guard")
        Ui.navItems["session_guard"].sub.Value := recRunning ? "● Running" : "Keep-Alive & Rejoin"

    RefreshBakeryUi()
    RefreshStockingsUi()
    if (Ui.activeMacro = "session_guard") {
        RefreshReconnectList(false)
        LoadReconnectLogIncremental(false)
    }
}

AppendReconnectLogLine(timeStr, msg) {
    if !(IsObject(Ui) && Ui.recLogHwnd)
        return
    try {
        hwnd := Ui.recLogHwnd
        lineCount := SendMessage(0x00BA, 0, 0, hwnd)
        if (lineCount > 600) {
            cutPos := SendMessage(0x00BB, 200, 0, hwnd)
            if (cutPos > 0) {
                crTrim := Buffer(8, 0)
                NumPut("int", 0, "int", cutPos, crTrim)
                SendMessage(0x0437, 0, crTrim.Ptr, hwnd)
                SendMessage(0x00C2, 0, StrPtr(""), hwnd)
            }
        }
        msgColor := IsErrorLogMsg(msg) ? 0x004D4DFF : 0x00F5F4F4
        AppendColoredRun(hwnd, timeStr "  ", 0x00776E6E)
        AppendColoredRun(hwnd, msg "`r`n", msgColor)
        SendMessage(0x0115, 7, 0, hwnd)
    }
}

LoadReconnectLogIncremental(reset := false) {
    if !(IsObject(Ui) && Ui.recLogHwnd)
        return
    path := ScriptRunner.GuardLogPath
    if !FileExist(path)
        return
    try {
        size := FileGetSize(path)
        if (reset || size < Ui.recLogOffset) {
            Ui.recLogOffset := 0
            crAll := Buffer(8, 0)
            NumPut("int", 0, "int", -1, crAll)
            SendMessage(0x0437, 0, crAll.Ptr, Ui.recLogHwnd)
            SendMessage(0x00C2, 0, StrPtr(""), Ui.recLogHwnd)
        }
        if (size <= Ui.recLogOffset)
            return
        f := FileOpen(path, "r", "UTF-8")
        if !f
            return
        f.Pos := Ui.recLogOffset
        chunk := f.Read()
        Ui.recLogOffset := f.Pos
        f.Close()
        for ln in StrSplit(StrReplace(chunk, "`r`n", "`n"), "`n") {
            if (ln = "")
                continue
            if RegExMatch(ln, "^(\d{2}:\d{2}:\d{2})\s{2}(.*)$", &m)
                AppendReconnectLogLine(m[1], m[2])
            else
                AppendReconnectLogLine(FormatTime(, "HH:mm:ss"), ln)
        }
    }
}

ClearReconnectLogView() {
    if (IsObject(Ui) && Ui.recLogHwnd) {
        crAll := Buffer(8, 0)
        NumPut("int", 0, "int", -1, crAll)
        SendMessage(0x0437, 0, crAll.Ptr, Ui.recLogHwnd)
        SendMessage(0x00C2, 0, StrPtr(""), Ui.recLogHwnd)
    }
    try {
        EnsureDir(A_ScriptDir "\lib\logs")
        f := FileOpen(ScriptRunner.GuardLogPath, "w")
        if f
            f.Close()
        Ui.recLogOffset := 0
    }
}

ResolveAccountNamesOnStartup() {
    try {
        if ReconnectAccounts.ResolveDefaultNames() {
            RefreshReconnectList(false)
            AppendReconnectLogLine(FormatTime(, "HH:mm:ss"), "Updated saved account name(s) from Roblox.")
        }
    }
}

; ============================================================================
;  Bakery Macro UI & Controls
; ============================================================================

BakeryIniGet(key, default := "") {
    return IniRead(IniPath(), "bakery", key, default)
}

BakeryCoinHintText() {
    x := BakeryIniGet("CoinBtnX", "0.6570")
    y := BakeryIniGet("CoinBtnY", "0.4151")
    return "Coin: (" x ", " y ")  ·  K/M/B/T"
}

StartBakeryFromGui() {
    scriptPath := A_ScriptDir "\lib\scripts\Bakery.ahk"
    if ScriptRunner.Start("bakery", scriptPath)
        RefreshBakeryUi()
}

StopBakeryFromGui() {
    ScriptRunner.Stop("bakery")
    RefreshBakeryUi()
}

TogglePauseBakeryFromGui() {
    if !ScriptRunner.IsRunning("bakery")
        return
    flag := ScriptRunner.BakeryPauseFlag
    if FileExist(flag) {
        try FileDelete flag
        AppendBakeryLogLine(FormatTime(, "HH:mm:ss"), "Resumed Bakery.")
    } else {
        ScriptRunner.EnsureIpc()
        try {
            f := FileOpen(flag, "w")
            if f {
                f.Write("pause")
                f.Close()
            }
        }
        AppendBakeryLogLine(FormatTime(, "HH:mm:ss"), "Paused Bakery.")
    }
    RefreshBakeryUi()
}

SaveBakeryMinValue() {
    SaveBakeryThreshold(Ui.bakMinValEdit, "MinVipValue", "Min VIP cookie value")
}

SaveBakeryMinDevValue() {
    SaveBakeryThreshold(Ui.bakMinDevEdit, "MinDevValue", "Min Dev cookie value")
}

SaveBakeryThreshold(editCtrl, iniKey, label) {
    if !IsObject(editCtrl)
        return
    raw := Trim(editCtrl.Value)
    numStr := StrReplace(raw, ",", "")
    parsed := -1
    if RegExMatch(numStr, "i)^(\d+(?:\.\d+)?)\s*([KMBT])?$", &m) {
        parsed := Number(m[1])
        suf := StrUpper(m[2])
        if (suf = "K")
            parsed *= 1000
        else if (suf = "M")
            parsed *= 1000000
        else if (suf = "B")
            parsed *= 1000000000
        else if (suf = "T")
            parsed *= 1000000000000
    }
    if (parsed < 0) {
        Ui.win.Opt("+OwnDialogs")
        MsgBox "Enter a valid number (e.g. 100, 2.5K, 1M)."
        return
    }
    parsed := Round(parsed)
    IniWrite parsed, IniPath(), "bakery", iniKey
    editCtrl.Value := String(parsed)
    AppendBakeryLogLine(FormatTime(, "HH:mm:ss"), label " saved: " parsed)
}

ToggleBakeryIni(key, btn, default := "1") {
    cur := BakeryIniGet(key, default) != "0"
    newVal := cur ? 0 : 1
    IniWrite newVal, IniPath(), "bakery", key
    UpdateToggleButton(btn, newVal)
    AppendBakeryLogLine(FormatTime(, "HH:mm:ss"), key ": " (newVal ? "ON" : "OFF"))
}

SaveBakeryCoinBtn() {
    if Ui.bakPickingCoin
        return
    Ui.bakPickingCoin := true
    bw := Number(BakeryIniGet("WindowW", "1024")), bh := Number(BakeryIniGet("WindowH", "768"))
    try ForceWindowSize(bw, bh)
    ToolTip "Open Teleport menu in Roblox (" bw "x" bh "), then click the Christmas Bakery coin icon (Esc cancels)...", 10, 10
    try {
        while GetKeyState("LButton", "P")
            Sleep 20
        deadline := A_TickCount + 20000
        clicked := false
        while (A_TickCount < deadline) {
            if GetKeyState("Escape", "P")
                break
            if GetKeyState("LButton", "P") {
                clicked := true
                break
            }
            Sleep 25
        }
        ToolTip()
        if !clicked
            return
        MouseGetPos &mx, &my, &hitHwnd
        try {
            if !ScriptRunner.IsRobloxProcessHwnd(hitHwnd) {
                Ui.win.Opt("+OwnDialogs")
                MsgBox "Click inside the Roblox window."
                return
            }
            WinGetClientPos &cx, &cy, &cw, &ch, "ahk_id " hitHwnd
            fx := Round((mx - cx) / cw, 4)
            fy := Round((my - cy) / ch, 4)
            IniWrite fx, IniPath(), "bakery", "CoinBtnX"
            IniWrite fy, IniPath(), "bakery", "CoinBtnY"
            IniWrite 1, IniPath(), "bakery", "CoinBtnSaved"
            if IsObject(Ui.bakCoinText)
                Ui.bakCoinText.Value := BakeryCoinHintText()
            AppendBakeryLogLine(FormatTime(, "HH:mm:ss"), "Saved Bakery coin button: (" fx ", " fy ")")
        }
    } finally {
        ToolTip()
        Ui.bakPickingCoin := false
    }
}

OpenSettingsIni() {
    path := IniPath()
    if !FileExist(path)
        return
    try Run 'notepad.exe "' path '"'
}

RefreshBakeryUi() {
    running := ScriptRunner.IsRunning("bakery")
    if (IsObject(Ui.bakStatusDot) && IsObject(Ui.bakStatusText)) {
        if running {
            phase := "running"
            try phase := IniRead(ScriptRunner.BakeryStatePath, "status", "Phase", "running")
            Ui.bakStatusDot.Opt("cFFFFFF")
            Ui.bakStatusText.Opt("cFFFFFF")
            label := (phase = "waiting_dev" ? "WAITING DEV" : (phase = "waiting_vip" ? "WAITING VIP" : (phase = "paused" ? "PAUSED" : (phase = "error" ? "ERROR" : "RUNNING"))))
            Ui.bakStatusText.Value := label
        } else {
            Ui.bakStatusDot.Opt("c71717A")
            Ui.bakStatusText.Opt("cE4E4E7")
            Ui.bakStatusText.Value := "STOPPED"
        }
    }
    if (IsObject(Ui.bakStatsText) && FileExist(ScriptRunner.BakeryStatePath)) {
        try {
            made := IniRead(ScriptRunner.BakeryStatePath, "stats", "CookiesMade", "0")
            sold := IniRead(ScriptRunner.BakeryStatePath, "stats", "CookiesSold", "0")
            vip := IniRead(ScriptRunner.BakeryStatePath, "stats", "VipSold", "0")
            dev := IniRead(ScriptRunner.BakeryStatePath, "stats", "DevSold", "0")
            lastV := IniRead(ScriptRunner.BakeryStatePath, "stats", "LastValue", "0")
            Ui.bakStatsText.Value := "Made: " made "  ·  Sold: " sold "  ·  VIP: " vip "  ·  Dev: " dev "  ·  Last: " (lastV != "0" && lastV != "-1" ? lastV : "—")
        }
    }
    if (Ui.activeMacro = "bakery")
        LoadBakeryLogIncremental(false)
}

AppendBakeryLogLine(timeStr, msg) {
    if !(IsObject(Ui) && Ui.bakLogHwnd)
        return
    try {
        hwnd := Ui.bakLogHwnd
        lineCount := SendMessage(0x00BA, 0, 0, hwnd)
        if (lineCount > 600) {
            cutPos := SendMessage(0x00BB, 200, 0, hwnd)
            if (cutPos > 0) {
                crTrim := Buffer(8, 0)
                NumPut("int", 0, "int", cutPos, crTrim)
                SendMessage(0x0437, 0, crTrim.Ptr, hwnd)
                SendMessage(0x00C2, 0, StrPtr(""), hwnd)
            }
        }
        msgColor := IsErrorLogMsg(msg) ? 0x004D4DFF : 0x00F5F4F4
        AppendColoredRun(hwnd, timeStr "  ", 0x00776E6E)
        AppendColoredRun(hwnd, msg "`r`n", msgColor)
        SendMessage(0x0115, 7, 0, hwnd)
    }
}

LoadBakeryLogIncremental(reset := false) {
    if !(IsObject(Ui) && Ui.bakLogHwnd)
        return
    path := ScriptRunner.BakeryLogPath
    if !FileExist(path)
        return
    try {
        size := FileGetSize(path)
        if (reset || size < Ui.bakLogOffset) {
            Ui.bakLogOffset := 0
            crAll := Buffer(8, 0)
            NumPut("int", 0, "int", -1, crAll)
            SendMessage(0x0437, 0, crAll.Ptr, Ui.bakLogHwnd)
            SendMessage(0x00C2, 0, StrPtr(""), Ui.bakLogHwnd)
        }
        if (size <= Ui.bakLogOffset)
            return
        f := FileOpen(path, "r", "UTF-8")
        if !f
            return
        f.Pos := Ui.bakLogOffset
        chunk := f.Read()
        Ui.bakLogOffset := f.Pos
        f.Close()
        for ln in StrSplit(StrReplace(chunk, "`r`n", "`n"), "`n") {
            if (ln = "")
                continue
            if RegExMatch(ln, "^(\d{2}:\d{2}:\d{2})\s{2}(.*)$", &m)
                AppendBakeryLogLine(m[1], m[2])
            else
                AppendBakeryLogLine(FormatTime(, "HH:mm:ss"), ln)
        }
    }
}

ClearBakeryLogView() {
    if (IsObject(Ui) && Ui.bakLogHwnd) {
        crAll := Buffer(8, 0)
        NumPut("int", 0, "int", -1, crAll)
        SendMessage(0x0437, 0, crAll.Ptr, Ui.bakLogHwnd)
        SendMessage(0x00C2, 0, StrPtr(""), Ui.bakLogHwnd)
    }
    try {
        EnsureDir(A_ScriptDir "\lib\logs")
        f := FileOpen(ScriptRunner.BakeryLogPath, "w")
        if f
            f.Close()
        Ui.bakLogOffset := 0
    }
}

; ============================================================================
;  Stockings Macro UI, Keybinds & Controls
; ============================================================================

StockingsKeybindDefs() {
    return [
        {field: "keyStart",  ini: "StartKey",  label: "Start",       def: "F1", allowMods: true},
        {field: "keyPause",  ini: "PauseKey",  label: "Pause",       def: "F8", allowMods: true},
        {field: "keyStop",   ini: "StopKey",   label: "Stop",        def: "F2", allowMods: true},
        {field: "keyClose",  ini: "CloseKey",  label: "Force Close", def: "F3", allowMods: true},
        {field: "keyReload", ini: "ReloadKey", label: "Reload",      def: "F5", allowMods: true}
    ]
}

LoadStockingsKeybinds() {
    if !IsObject(Ui.stkKeys)
        Ui.stkKeys := {}
    path := IniPath()
    for def in StockingsKeybindDefs() {
        val := IniRead(path, "stockings_keybinds", def.ini, "`n")
        if (val = "`n") {
            val := def.def
            try IniWrite val, path, "stockings_keybinds", def.ini
        }
        Ui.stkKeys.%def.field% := val
    }
}

AddStockingsKeyBadge(g, x, y, w, h, text, def, track := 0) {
    edges := AddBorderRect(g, x, y, w, h, "303036")
    g.SetFont("s8 Bold cFFFFFF", "Consolas")
    lbl := g.Add("Text", Format("x{} y{} w{} h{} +0x200 +Center Background1A1A1E", x + 1, y + 1, w - 2, h - 2), text)
    field := def.field
    lbl.OnEvent("Click", (*) => CaptureStockingsKeybind(field))
    if IsObject(track) {
        for e in edges
            track.Push(e)
        track.Push(lbl)
    }
    return {edges: edges, label: lbl}
}

RefreshStockingsKeybindUi() {
    if !(IsObject(Ui) && IsObject(Ui.win) && IsObject(Ui.stkKeys))
        return
    for def in StockingsKeybindDefs() {
        if Ui.stkBindBtns.Has(def.field) {
            badge := Ui.stkBindBtns[def.field]
            badge.label.Value := FormatKeyLabel(Ui.stkKeys.%def.field%)
            SetBorderColor(badge.edges, "303036")
            badge.label.Opt("Background1A1A1E cFFFFFF")
        }
    }
    if Ui.stkActionBtns.Has("start")
        Ui.stkActionBtns["start"].Value := "Start  [" FormatKeyLabel(Ui.stkKeys.keyStart) "]"
    if Ui.stkActionBtns.Has("pause")
        Ui.stkActionBtns["pause"].Value := "Pause  [" FormatKeyLabel(Ui.stkKeys.keyPause) "]"
    if Ui.stkActionBtns.Has("stop")
        Ui.stkActionBtns["stop"].Value := "Stop  [" FormatKeyLabel(Ui.stkKeys.keyStop) "]"
    if Ui.stkActionBtns.Has("close")
        Ui.stkActionBtns["close"].Value := "Close  [" FormatKeyLabel(Ui.stkKeys.keyClose) "]"
}

CaptureStockingsKeybind(field) {
    if Ui.capturing
        return
    if ScriptRunner.IsRunning("stockings") {
        Ui.win.Opt("+OwnDialogs")
        MsgBox "Stop Stockings before changing its keybinds."
        return
    }
    targetDef := ""
    for def in StockingsKeybindDefs() {
        if (def.field = field) {
            targetDef := def
            break
        }
    }
    if !IsObject(targetDef)
        return

    Ui.capturing := true
    badge := Ui.stkBindBtns[field]
    SetBorderColor(badge.edges, "FFFFFF")
    badge.label.Opt("BackgroundFFFFFF c0A0A0C")
    badge.label.Value := "Press key..."
    DisableActionHotkeys()

    ih := InputHook("L0 T8")
    ih.KeyOpt("{All}", "E")
    ih.KeyOpt("{LControl}{RControl}{LAlt}{RAlt}{LShift}{RShift}{LWin}{RWin}", "-E")
    ih.Start()
    ih.Wait()
    endKey := ih.EndKey

    Ui.capturing := false
    if (endKey = "" || endKey = "Escape") {
        ApplyKeybinds()
        return
    }

    mods := ""
    if (targetDef.allowMods) {
        if GetKeyState("Ctrl", "P")
            mods .= "^"
        if GetKeyState("Alt", "P")
            mods .= "!"
        if GetKeyState("Shift", "P")
            mods .= "+"
    }
    newSpec := mods endKey

    normNew := NormalizeHotkeySpec(newSpec)
    for def in StockingsKeybindDefs() {
        if (def.field = field)
            continue
        if (NormalizeHotkeySpec(Ui.stkKeys.%def.field%) = normNew) {
            AppendStockingsLogLine(FormatTime(, "HH:mm:ss"), "Keybind conflict: '" FormatKeyLabel(newSpec) "' is already bound to " def.label ".")
            ApplyKeybinds()
            return
        }
    }

    Ui.stkKeys.%field% := newSpec
    IniWrite newSpec, IniPath(), "stockings_keybinds", targetDef.ini
    AppendStockingsLogLine(FormatTime(, "HH:mm:ss"), "Keybind saved: " targetDef.label " = " FormatKeyLabel(newSpec))
    ApplyKeybinds()
}

ResetStockingsKeybindsToDefault() {
    if ScriptRunner.IsRunning("stockings") {
        Ui.win.Opt("+OwnDialogs")
        MsgBox "Stop Stockings before resetting its keybinds."
        return
    }
    for def in StockingsKeybindDefs() {
        Ui.stkKeys.%def.field% := def.def
        IniWrite def.def, IniPath(), "stockings_keybinds", def.ini
    }
    AppendStockingsLogLine(FormatTime(, "HH:mm:ss"), "Stockings keybinds reset to defaults.")
    ApplyKeybinds()
}

StockingsIniGet(key, default := "") {
    return IniRead(IniPath(), "stockings", key, default)
}

StartStockingsFromGui() {
    scriptPath := A_ScriptDir "\lib\scripts\Stockings.ahk"
    if ScriptRunner.Start("stockings", scriptPath)
        RefreshStockingsUi()
}

StopStockingsFromGui() {
    ScriptRunner.Stop("stockings")
    RefreshStockingsUi()
}

TogglePauseStockingsFromGui() {
    if !ScriptRunner.IsRunning("stockings")
        return
    flag := ScriptRunner.StockingsPauseFlag
    if FileExist(flag) {
        try FileDelete flag
        AppendStockingsLogLine(FormatTime(, "HH:mm:ss"), "Resumed Stockings.")
    } else {
        ScriptRunner.EnsureIpc()
        try {
            f := FileOpen(flag, "w")
            if f {
                f.Write("pause")
                f.Close()
            }
        }
        AppendStockingsLogLine(FormatTime(, "HH:mm:ss"), "Paused Stockings.")
    }
    RefreshStockingsUi()
}

SaveStockingsRetrySec() {
    if !IsObject(Ui.stkRetryEdit)
        return
    raw := Trim(Ui.stkRetryEdit.Value)
    if (!IsNumber(raw) || Number(raw) < 0) {
        Ui.win.Opt("+OwnDialogs")
        MsgBox "Enter a valid number of seconds (e.g. 0, 30, 60)."
        return
    }
    sec := Round(Number(raw))
    IniWrite sec, IniPath(), "stockings", "RetrySec"
    Ui.stkRetryEdit.Value := String(sec)
    AppendStockingsLogLine(FormatTime(, "HH:mm:ss"), "Retry delay saved: " sec "s")
}

ToggleStockingsIni(key, btn, default := "1") {
    cur := StockingsIniGet(key, default) != "0"
    newVal := cur ? 0 : 1
    IniWrite newVal, IniPath(), "stockings", key
    UpdateToggleButton(btn, newVal)
    AppendStockingsLogLine(FormatTime(, "HH:mm:ss"), key ": " (newVal ? "ON" : "OFF"))
}

RefreshStockingsUi() {
    running := ScriptRunner.IsRunning("stockings")
    if (IsObject(Ui.stkStatusDot) && IsObject(Ui.stkStatusText)) {
        if running {
            phase := "running"
            try phase := IniRead(ScriptRunner.StockingsStatePath, "status", "Phase", "running")
            Ui.stkStatusDot.Opt("cFFFFFF")
            Ui.stkStatusText.Opt("cFFFFFF")
            label := (phase = "opening" ? "OPENING" : (phase = "waiting" ? "WAITING" : (phase = "paused" ? "PAUSED" : (phase = "error" ? "ERROR" : "RUNNING"))))
            Ui.stkStatusText.Value := label
        } else {
            Ui.stkStatusDot.Opt("c71717A")
            Ui.stkStatusText.Opt("cE4E4E7")
            Ui.stkStatusText.Value := "STOPPED"
        }
    }
    if (IsObject(Ui.stkStatsText) && FileExist(ScriptRunner.StockingsStatePath)) {
        try {
            runs := IniRead(ScriptRunner.StockingsStatePath, "stats", "Runs", "0")
            opened := IniRead(ScriptRunner.StockingsStatePath, "stats", "Opened", "0")
            fixes := IniRead(ScriptRunner.StockingsStatePath, "stats", "ArrowFixes", "0")
            lastS := IniRead(ScriptRunner.StockingsStatePath, "stats", "LastStatus", "—")
            Ui.stkStatsText.Value := "Runs: " runs "  ·  Opened: " opened "  ·  Arrow Fixes: " fixes "  ·  Last: " (lastS != "" ? lastS : "—")
        }
    }
    if (Ui.activeMacro = "stockings")
        LoadStockingsLogIncremental(false)
}

AppendStockingsLogLine(timeStr, msg) {
    if !(IsObject(Ui) && Ui.stkLogHwnd)
        return
    try {
        hwnd := Ui.stkLogHwnd
        lineCount := SendMessage(0x00BA, 0, 0, hwnd)
        if (lineCount > 600) {
            cutPos := SendMessage(0x00BB, 200, 0, hwnd)
            if (cutPos > 0) {
                crTrim := Buffer(8, 0)
                NumPut("int", 0, "int", cutPos, crTrim)
                SendMessage(0x0437, 0, crTrim.Ptr, hwnd)
                SendMessage(0x00C2, 0, StrPtr(""), hwnd)
            }
        }
        msgColor := IsErrorLogMsg(msg) ? 0x004D4DFF : (SubStr(msg, 1, 6) = "TRACE " ? 0x00887E7E : 0x00F5F4F4)
        AppendColoredRun(hwnd, timeStr "  ", 0x00776E6E)
        AppendColoredRun(hwnd, msg "`r`n", msgColor)
        SendMessage(0x0115, 7, 0, hwnd)
    }
}

LoadStockingsLogIncremental(reset := false) {
    if !(IsObject(Ui) && Ui.stkLogHwnd)
        return
    path := ScriptRunner.StockingsLogPath
    if !FileExist(path)
        return
    try {
        size := FileGetSize(path)
        if (reset || size < Ui.stkLogOffset) {
            Ui.stkLogOffset := 0
            crAll := Buffer(8, 0)
            NumPut("int", 0, "int", -1, crAll)
            SendMessage(0x0437, 0, crAll.Ptr, Ui.stkLogHwnd)
            SendMessage(0x00C2, 0, StrPtr(""), Ui.stkLogHwnd)
        }
        if (size <= Ui.stkLogOffset)
            return
        f := FileOpen(path, "r", "UTF-8")
        if !f
            return
        f.Pos := Ui.stkLogOffset
        chunk := f.Read()
        Ui.stkLogOffset := f.Pos
        f.Close()
        for ln in StrSplit(StrReplace(chunk, "`r`n", "`n"), "`n") {
            if (ln = "")
                continue
            if RegExMatch(ln, "^(\d{2}:\d{2}:\d{2})\s{2}(.*)$", &m)
                AppendStockingsLogLine(m[1], m[2])
            else
                AppendStockingsLogLine(FormatTime(, "HH:mm:ss"), ln)
        }
    }
}

ClearStockingsLogView() {
    if (IsObject(Ui) && Ui.stkLogHwnd) {
        crAll := Buffer(8, 0)
        NumPut("int", 0, "int", -1, crAll)
        SendMessage(0x0437, 0, crAll.Ptr, Ui.stkLogHwnd)
        SendMessage(0x00C2, 0, StrPtr(""), Ui.stkLogHwnd)
    }
    try {
        EnsureDir(A_ScriptDir "\lib\logs")
        f := FileOpen(ScriptRunner.StockingsLogPath, "w")
        if f
            f.Close()
        Ui.stkLogOffset := 0
    }
}
