; Map coordinates are calibrated to the live 3D arena (x = east, y = south).
BuildMapData() {
    m := {}
    m.nodes := Map()
    m.nodes["spawn"] := [420, 512]
    m.nodes["base"] := [420, 505]
    m.nodes["south"] := [420, 421]
    m.nodes["preTree"] := [424, 386]
    m.nodes["plazaMid"] := [384, 362]
    m.nodes["gapN"] := [381, 323]
    m.nodes["dl0"] := [341, 377]

    m.nodes["b1"] := [374, 506]
    m.nodes["b2"] := [330, 500]
    m.nodes["b3"] := [270, 480]
    m.nodes["dSW"] := [229, 468]
    m.nodes["w10"] := [217, 448]
    m.nodes["w1"] := [204, 418]
    m.nodes["w26"] := [187, 386]
    m.nodes["w2"] := [181, 360]
    m.nodes["w2p"] := [184, 342]
    m.nodes["portalW"] := [200, 328]

    m.nodes["e1"] := [467, 513]
    m.nodes["e2"] := [511, 502]
    m.nodes["e25"] := [536, 485]
    m.nodes["e3"] := [559, 472]
    m.nodes["dSE"] := [596, 449]
    m.nodes["x1"] := [632, 398]
    m.nodes["x14"] := [641, 392]
    m.nodes["x15"] := [642, 370]
    m.nodes["x2"] := [642, 358]
    m.nodes["x2p"] := [643, 336]
    m.nodes["portalE"] := [630, 314]

    m.nodes["hw1"] := [242, 326]
    m.nodes["hw2"] := [297, 324]
    m.nodes["hw3"] := [342, 323]
    m.nodes["he3"] := [516, 314]
    m.nodes["he2"] := [536, 314]
    m.nodes["he1"] := [587, 314]

    m.nodes["dl3"] := [270, 437]
    m.nodes["dl2"] := [304, 410]
    m.nodes["dl1"] := [336, 380]
    m.nodes["dr2"] := [515, 408]
    m.nodes["dr1"] := [461, 375]
    m.nodes["dr0"] := [475, 328]

    m.nodes["n1"] := [418, 285]
    m.nodes["n2"] := [420, 234]
    m.nodes["oa1"] := [387, 232]
    m.nodes["station"] := [350, 214]
    m.nodes["oa2"] := [307, 276]
    m.nodes["oa3"] := [298, 299]
    m.nodes["ia1"] := [395, 277]
    m.nodes["egg"] := [366, 287]
    m.nodes["n7"] := [640, 297]
    m.nodes["ob1"] := [463, 240]
    m.nodes["ob2"] := [504, 260]
    m.nodes["ob3"] := [522, 271]
    m.nodes["ob4"] := [536, 294]
    m.nodes["ib1"] := [454, 248]
    m.nodes["ib2"] := [489, 258]
    m.nodes["ib3"] := [508, 286]

    m.roads := [
        "spawn base south preTree plazaMid gapN hw3 hw2 hw1 portalW",
        "dr0 he3 he2 he1 portalE n7",
        "base b1 b2 b3 dSW",
        "dSW w10 w1 w26 w2 w2p portalW",
        "base e1 e2 e25 e3 dSE x1 x14 x15 x2 x2p portalE",
        "dl0 dl1 dl2 dl3 dSW",
        "dr0 dr1 dr2 dSE",
        "n1 n2",
        "n2 oa1 station",
        "oa2 oa3 hw2",
        "n1 ia1 egg",
        "ia1 gapN",
        "n2 ob1 ob2 ob3 ob4 he2",
        "n1 ib1 ib2 ib3 he3"]

    m.houses := Map()
    m.houses[1] := [549, 390]
    m.houses[2] := [672, 364]
    m.houses[3] := [633, 435]
    m.houses[4] := [547, 341]
    m.houses[5] := [618, 376, 1, 20]
    m.houses[6] := [493, 478]
    m.houses[7] := [654, 279, 1, 22]
    m.houses[8] := [395, 439]
    m.houses[9] := [220, 299]
    m.houses[10] := [192, 443]
    m.houses[11] := [368, 392, 1, 25]
    m.houses[12] := [320, 518]
    m.houses[13] := [282, 409, 0]
    m.houses[14] := [158, 355]
    m.houses[15] := [295, 467]
    m.houses[16] := [582, 485]
    m.houses[17] := [281, 280]
    m.houses[18] := [289, 346]
    m.houses[19] := [598, 340]
    m.houses[20] := [234, 345]
    m.houses[21] := [236, 431]
    m.houses[22] := [346, 475, 1, 8]
    m.houses[23] := [495, 344]
    m.houses[24] := [618, 294, 1, 20]
    m.houses[25] := [591, 423]
    m.houses[26] := [213, 385]
    m.houses[27] := [527, 434]
    m.houses[28] := [460, 396]
    m.houses[29] := [530, 252]
    m.houses[30] := [661, 397, 1, 25]
    m.houses[31] := [308, 439]
    m.houses[32] := [537, 460]
    m.houses[33] := [515, 518]
    m.houses[34] := [556, 284]
    m.houses[35] := [255, 490]
    m.houses[36] := [442, 438]
    m.houses[37] := [164, 401]
    m.houses[38] := [333, 350]
    return m
}
