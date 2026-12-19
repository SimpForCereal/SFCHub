; ============================================================================
;  Monochrome Macro Hub GUI, Sidebar, Keybind Manager, VIP & Colored Log
; ============================================================================

MacroDefs() {
    return [
        {id: "present_delivery", name: "Present Delivery", sub: "Christmas Event", active: true},
        {id: "future_slot",      name: "+ Future Macro",   sub: "Coming soon",     active: false}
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

    g := Gui("-MaximizeBox", "Macro Hub — Present Delivery")
    g.BackColor := "0A0A0C"
    g.MarginX := 0
    g.MarginY := 0
    Ui.win := g
    Ui.pagePd := []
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
    g.Add("Text", "x16 y634 w124 h14 Background0D0D10", "v" APP_VERSION "  ·  Present Delivery")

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

    ; Bottom Card: Reconnect & Options
    TrackCtrl(pd, g.Add("Text", "x176 y487 w715 h164 +Disabled Background121215"))
    for e in AddBorderRect(g, 175, 486, 717, 166, "26262A")
        TrackCtrl(pd, e)

    g.SetFont("s8 Bold cA1A1AA", "Segoe UI")
    TrackCtrl(pd, g.Add("Text", "x189 y495 w200 h18 +0x200 Background121215", "RECONNECT  &  OPTIONS"))
    g.SetFont("s7 Norm c71717A", "Segoe UI")
    TrackCtrl(pd, g.Add("Text", "x520 y497 w358 h14 +Right Background121215", "Empty VIP link = pause on disconnect (no Alt+F4)"))
    TrackCtrl(pd, g.Add("Text", "x189 y518 w689 h1 Background222226"))

    g.SetFont("s9 Norm cD4D4D8", "Segoe UI")
    TrackCtrl(pd, g.Add("Text", "x189 y528 w56 h24 +0x200 Background121215", "VIP Link"))
    g.SetFont("s8 Norm cA1A1AA", "Segoe UI")
    Ui.vipText := TrackCtrl(pd, g.Add("Text", "x250 y528 w380 h24 +0x200 Background121215", VipStatusText()))
    AddMiniButton(g, 638, 528, 52, 24, "Test", (*) => TestVipFromGui(), pd)
    AddMiniButton(g, 696, 528, 96, 24, "Set VIP link", (*) => SetVipFromGui(), pd)
    AddMiniButton(g, 800, 528, 78, 24, "Clear", (*) => ClearVipFromGui(), pd)

    Ui.btn276 := AddToggleButton(g, 189, 560, 212, 24, "Rejoin on Error 276", Cfg.rejoinOn276, (*) => ToggleRejoin276(), pd)
    Ui.btnOcrFail := AddToggleButton(g, 413, 560, 212, 24, "OCR Fail Captures", Cfg.traceOcrFail, (*) => ToggleTraceOcrFail(), pd)
    g.SetFont("s7 Norm c71717A", "Segoe UI")
    TrackCtrl(pd, g.Add("Text", "x636 y565 w242 h14 +Right Background121215", "Non-276 disconnects close Roblox via Alt+F4"))

    g.SetFont("s9 Norm cD4D4D8", "Segoe UI")
    TrackCtrl(pd, g.Add("Text", "x189 y592 w56 h24 +0x200 Background121215", "Account"))
    g.SetFont("s8 Norm cA1A1AA", "Segoe UI")
    Ui.accountText := TrackCtrl(pd, g.Add("Text", "x250 y592 w464 h24 +0x200 Background121215", AccountStatusText()))
    AddMiniButton(g, 724, 592, 68, 24, "Set account", (*) => SetAccountFromGui(), pd)
    AddMiniButton(g, 800, 592, 78, 24, "Forget", (*) => ForgetAccountFromGui(), pd)

    g.SetFont("s9 Norm cD4D4D8", "Segoe UI")
    TrackCtrl(pd, g.Add("Text", "x189 y622 w56 h24 +0x200 Background121215", "Webhook"))
    g.SetFont("s8 Norm cA1A1AA", "Segoe UI")
    Ui.webhookText := TrackCtrl(pd, g.Add("Text", "x250 y622 w380 h24 +0x200 Background121215", WebhookStatusText()))
    AddMiniButton(g, 638, 622, 52, 24, "Test", (*) => TestWebhookFromGui(), pd)
    AddMiniButton(g, 696, 622, 96, 24, "Set webhook", (*) => SetWebhookFromGui(), pd)
    AddMiniButton(g, 800, 622, 78, 24, "Clear", (*) => ClearWebhookFromGui(), pd)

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
    g.Show("w910 h670")
}

OnNavClick(ctrl, id) {
    ctrl.OnEvent("Click", (*) => SwitchMacro(id))
}

SwitchMacro(id) {
    if (id = Ui.activeMacro)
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
    for c in Ui.pagePd
        c.Visible := showPd
    for c in Ui.pageFuture
        c.Visible := !showPd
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

VipStatusText() {
    return SecureVip.HasSaved() ? "Saved on this PC, used for VIP rejoin" : "None saved, disconnects pause macro"
}

SetVipFromGui() {
    Ui.win.Opt("+OwnDialogs")
    SecureVip.Setup()
    Ui.vipText.Value := VipStatusText()
}

ClearVipFromGui() {
    Ui.win.Opt("+OwnDialogs")
    SecureVip.Clear()
    Ui.vipText.Value := VipStatusText()
}

TestVipFromGui() {
    TestVipLink()
}

ToggleRejoin276() {
    Cfg.rejoinOn276 := Cfg.rejoinOn276 ? 0 : 1
    IniWrite Cfg.rejoinOn276, IniPath(), "reconnect", "RejoinOn276"
    UpdateToggleButton(Ui.btn276, Cfg.rejoinOn276)
    LogLine("Rejoin on Error 276: " (Cfg.rejoinOn276 ? "ON" : "OFF"))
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

ApplyKeybinds() {
    DisableActionHotkeys()
    used := Map()

    defs := [
        {spec: Cfg.keyStart,     star: false, fn: (*) => Guarded(HourlyRun),                             label: "Start"},
        {spec: Cfg.keyStop,      star: true,  fn: (*) => StopRunAction(),                                label: "Stop"},
        {spec: Cfg.keyClose,     star: true,  fn: (*) => ForceCloseAction(FormatKeyLabel(Cfg.keyClose)), label: "Force Close"},
        {spec: Cfg.keyCalibrate, star: false, fn: (*) => ResetCalibration(),                             label: "Calibrate"},
        {spec: Cfg.keyReload,    star: false, fn: (*) => ReloadScriptAction(),                           label: "Reload"},
        {spec: Cfg.keySaveTp,    star: false, fn: (*) => SaveTeleportButton(),                           label: "Save TP"},
        {spec: Cfg.keyPause,     star: true,  fn: (*) => TogglePause(),                                  label: "Pause"}
    ]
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

    ; Ctrl+<CalibrateKey> runs Auto-Calibrate immediately when Calibrate has no modifier
    calKey := BaseKeyName(Cfg.keyCalibrate)
    if (calKey != "" && KeyMods(Cfg.keyCalibrate) = "") {
        autoNorm := NormalizeHotkeySpec("^" calKey)
        if !used.Has(autoNorm) {
            used[autoNorm] := "Auto-Calibrate"
            RegisterOneHotkey("$^" calKey, (*) => Guarded(() => AutoCalibrateSpeed(true)))
        }
    }

    RefreshKeybindUi()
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

AccountStatusText() {
    return SecureAccount.HasSaved() ? "Saved on this PC, used for VIP rejoin" : "None saved, VIP rejoin uses the normal launch"
}

SetAccountFromGui() {
    Ui.win.Opt("+OwnDialogs")
    SecureAccount.Setup()
    Ui.accountText.Value := AccountStatusText()
}

ForgetAccountFromGui() {
    Ui.win.Opt("+OwnDialogs")
    SecureAccount.Forget()
    Ui.accountText.Value := AccountStatusText()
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
