local function cr(x)
    if cloneref then
        local ok, r = pcall(cloneref, x)
        if ok and r then return r end
    end
    return x
end
local Players = cr(game:GetService("Players"))
local Http = cr(game:GetService("HttpService"))
local ws = cr(game:GetService("Workspace"))
local http = request or http_request or (syn and syn.request)

if getgenv().ChessHelperCleanup then pcall(getgenv().ChessHelperCleanup) end

local cfg = {side = nil, depth = 10, tbl = 1, timeout = 9, auto = false, style = 0, opening = nil}
local marks, tableCache, moveCache = {}, nil, {}
local TYPES = {Pawn = "P", Knight = "N", Bishop = "B", Rook = "R", Queen = "Q", King = "K"}

local function hd(a, b) return Vector3.new(a.X - b.X, 0, a.Z - b.Z).Magnitude end

local function getTables(force)
    local ok = tableCache and #tableCache > 0
    if ok then
        for _, t in ipairs(tableCache) do
            if not (t.board.Parent and t.set.Parent) then ok = false break end
        end
    end
    if force or not ok then
        tableCache = {}
        for _, d in ipairs(ws:GetDescendants()) do
            if d:IsA("Model") and d.Name == "Board" and d.Parent and d.Parent:FindFirstChild("Pieces") then
                local sq, sum, n = {}, Vector3.zero, 0
                for _, p in ipairs(d:GetDescendants()) do
                    if p:IsA("BasePart") and p.Name:match("^[a-h][1-8]$") and not sq[p.Name] then
                        sq[p.Name] = p
                        sum += p.Position
                        n += 1
                    end
                end
                if n >= 64 then table.insert(tableCache, {set = d.Parent, board = d, sq = sq, center = sum / n}) end
            end
        end
    end
    local cam = ws.CurrentCamera
    local f = cam and cam.Focus.Position or Vector3.zero
    table.sort(tableCache, function(a, b) return (a.center - f).Magnitude < (b.center - f).Magnitude end)
    return tableCache
end

local function pieceWorldPos(m)
    local part = m:IsA("BasePart") and m or m:FindFirstChildWhichIsA("BasePart", true)
    if part then return part.Position end
    if m:IsA("Model") then return m:GetPivot().Position end
    return nil
end

local function nearestSquare(t, pos)
    local best, bd = nil, math.huge
    for name, part in pairs(t.sq) do
        local d = hd(part.Position, pos)
        if d < bd then best, bd = name, d end
    end
    if not best then return nil end
    if bd > math.max(t.sq[best].Size.X, t.sq[best].Size.Z) * 0.7 then return nil end
    return best
end

local function readBoard(t)
    local grid, c = {}, {K = 0, k = 0, P = 0, p = 0, tw = 0, tb = 0}
    local wS, wN, bS, bN = Vector3.zero, 0, Vector3.zero, 0
    local pieces = t.set:FindFirstChild("Pieces")
    if not pieces then return nil, "mesa sem pieces" end
    for _, m in ipairs(pieces:GetChildren()) do
        local color, kind = m.Name:match("^(%a+)_(%a+)$")
        local code = kind and TYPES[kind]
        if code and (color == "White" or color == "Black") then
            local pos = pieceWorldPos(m)
            local sq = pos and nearestSquare(t, pos)
            if sq then
                if grid[sq] then return nil, "duas pecas em " .. sq .. ". espere o lance acabar" end
                local ch = (color == "White") and code or code:lower()
                grid[sq] = ch
                c[ch] = (c[ch] or 0) + 1
                if color == "White" then
                    c.tw += 1; wS += pos; wN += 1
                else
                    c.tb += 1; bS += pos; bN += 1
                end
                local rank = tonumber(sq:sub(2, 2))
                if code == "P" and (rank == 1 or rank == 8) then return nil, "peao na ultima linha. espere" end
            end
        end
    end
    if c.K ~= 1 or c.k ~= 1 then return nil, ("reis %d/%d. espere a peca assentar"):format(c.K, c.k) end
    if c.P > 8 or c.p > 8 or c.tw > 16 or c.tb > 16 then return nil, "contagem de pecas invalida" end
    local rows = {}
    for rank = 8, 1, -1 do
        local s, e = "", 0
        for f = 0, 7 do
            local v = grid[string.char(97 + f) .. rank]
            if v then
                if e > 0 then s ..= e; e = 0 end
                s ..= v
            else
                e += 1
            end
        end
        if e > 0 then s ..= e end
        table.insert(rows, s)
    end
    return table.concat(rows, "/"), nil, (wN > 0 and wS / wN or nil), (bN > 0 and bS / bN or nil)
end

local function detectSide(t, wAvg, bAvg)
    local lp = Players.LocalPlayer
    local hum = lp and lp.Character and lp.Character:FindFirstChildOfClass("Humanoid")
    local seat = hum and hum.SeatPart
    if seat and seat:IsDescendantOf(t.set) then
        local n = seat.Name:lower()
        if n:find("white", 1, true) then return "w" end
        if n:find("black", 1, true) then return "b" end
    end
    local cam = ws.CurrentCamera
    if cam and wAvg and bAvg then
        local cp = cam.CFrame.Position
        return (hd(cp, wAvg) <= hd(cp, bAvg)) and "w" or "b"
    end
    return "w"
end

-- engines
local function mm(s)
    s = tostring(s or "")
    return s:match("bestmove%s+(%a%d%a%d%a?)") or s:match("^(%a%d%a%d%a?)")
end

local function req(opt)
    local ok, r = pcall(http, opt)
    if ok and r and r.Body then return r end
    return nil
end

local function jd(r)
    local ok, d = pcall(function() return Http:JSONDecode(r.Body) end)
    if ok and type(d) == "table" then return d end
    return nil
end

local function lichess(fen, n)
    local r = req({Url = "https://lichess.org/api/cloud-eval?multiPv=" .. n .. "&fen=" .. Http:UrlEncode(fen), Method = "GET"})
    local d = r and r.StatusCode == 200 and jd(r)
    if not d or not d.pvs then return nil end
    local l = {}
    for _, pv in ipairs(d.pvs) do
        local m = mm(pv.moves)
        if m then table.insert(l, {mv = m, cp = pv.cp, mate = pv.mate}) end
    end
    return #l > 0 and l or nil
end

local SRC = {
    {"lichess", function(f)
        local l = lichess(f, 1)
        return l and l[1].mv, l and {cp = l[1].cp, mate = l[1].mate}
    end},
    {"chess-api", function(f)
        local r = req({Url = "https://chess-api.com/v1", Method = "POST", Headers = {["Content-Type"] = "application/json"},
            Body = Http:JSONEncode({fen = f, depth = math.min(cfg.depth, 14), variants = 1})})
        local d = r and jd(r)
        return d and mm(d.lan or d.move)
    end},
    {"stockfish", function(f)
        local r = req({Url = "https://stockfish.online/api/s/v2.php?fen=" .. Http:UrlEncode(f) .. "&depth=" .. math.min(cfg.depth, 12), Method = "GET"})
        local d = r and jd(r)
        return d and mm(d.bestmove)
    end},
}

local function race(fen, tick)
    local result, done = nil, 0
    for _, s in ipairs(SRC) do
        task.spawn(function()
            local ok, mv, ev = pcall(s[2], fen)
            if ok and mv and not result then result = {mv = mv, src = s[1], ev = ev} end
            done += 1
        end)
    end
    local t0 = os.clock()
    while not result and done < #SRC do
        local el = os.clock() - t0
        if el >= cfg.timeout then break end
        if tick then tick(el) end
        task.wait(0.05)
    end
    return result, os.clock() - t0
end

local function getBest(fen, tick)
    if not http then return nil, "executor sem request" end
    local cached = moveCache[fen]
    if cached then return cached.mv, nil, "cache", 0, cached.ev end
    local r, el = race(fen, tick)
    if not r then return nil, ("sem resposta em %ds. tente de novo"):format(cfg.timeout) end
    moveCache[fen] = {mv = r.mv, ev = r.ev}
    return r.mv, nil, r.src, el, r.ev
end

-- estilos: 1 agressivo, 2 mortal, 3 captura (trocas e capturas rapidas)
local VAL = {P = 1, N = 3, B = 3, R = 5, Q = 9, K = 0}
local TOL = {[1] = 60, [2] = 150, [3] = 250, [4] = 120}
local MULT = {[1] = 1, [2] = 2, [3] = 1, [4] = 1}
local LABEL = {[1] = "agressivo", [2] = "mortal", [3] = "captura", [4] = "mate"}

local function sign(n) return n > 0 and 1 or (n < 0 and -1 or 0) end
local function sqXY(s) return s:byte(1) - 96, tonumber(s:sub(2, 2)) end
local function XYsq(x, y)
    if x < 1 or x > 8 or y < 1 or y > 8 then return nil end
    return string.char(96 + x) .. y
end

local function parseGrid(pl)
    local g, r = {}, 8
    for row in pl:gmatch("[^/]+") do
        local f = 0
        for ch in row:gmatch(".") do
            local n = tonumber(ch)
            if n then f += n else g[string.char(97 + f) .. r] = ch; f += 1 end
        end
        r -= 1
    end
    return g
end

local function attacks(g, from, piece, to)
    local fx, fy = sqXY(from)
    local tx, ty = sqXY(to)
    local dx, dy = tx - fx, ty - fy
    local k = piece:upper()
    if k == "P" then return dy == ((piece == "P") and 1 or -1) and math.abs(dx) == 1 end
    if k == "N" then return math.abs(dx) * math.abs(dy) == 2 end
    if k == "K" then return math.max(math.abs(dx), math.abs(dy)) == 1 end
    local diag = math.abs(dx) == math.abs(dy) and dx ~= 0
    local line = (dx == 0) ~= (dy == 0)
    if (k == "B" and not diag) or (k == "R" and not line) or (k == "Q" and not (diag or line)) then return false end
    local sx, sy = sign(dx), sign(dy)
    local x, y = fx + sx, fy + sy
    while x ~= tx or y ~= ty do
        if g[XYsq(x, y)] then return false end
        x += sx; y += sy
    end
    return true
end

local function bonus(g, mv, white, mult)
    local from, to, promo = mv:sub(1, 2), mv:sub(3, 4), mv:sub(5, 5)
    local piece = g[from]
    if not piece then return 0 end
    if cfg.style == 4 then
        -- estilo mate: xeque, ataque ao rei e capturas
        local b, cap = 0, g[to]
        if cap then b += 40 + 15 * (VAL[cap:upper()] or 0) end
        if promo ~= "" then b += 100 end
        local g2 = table.clone(g)
        g2[from] = nil
        local placed = piece
        if promo ~= "" then placed = white and promo:upper() or promo:lower() end
        g2[to] = placed
        local kc = white and "k" or "K"
        for sq, ch in pairs(g2) do
            if ch == kc then
                if attacks(g2, to, placed, sq) then b += 150 end
                local kx, ky = sqXY(sq)
                local tx, ty = sqXY(to)
                if math.max(math.abs(kx - tx), math.abs(ky - ty)) <= 2 then b += 25 end
                break
            end
        end
        return b
    end
    local capMode = cfg.style == 3
    local pv = VAL[piece:upper()] or 0
    local b, cap = 0, g[to]
    if cap then
        if capMode then
            -- captura a peca mais valiosa com a menos valiosa
            b += 200 + 100 * (VAL[cap:upper()] or 0) - 10 * pv
        else
            b += 40 + 15 * (VAL[cap:upper()] or 0)
        end
    end
    if piece:upper() == "P" and not cap and from:sub(1, 1) ~= to:sub(1, 1) then
        b += capMode and 250 or 55
    end
    if promo ~= "" then b += 100 end
    local g2 = table.clone(g)
    g2[from] = nil
    local placed = piece
    if promo ~= "" then placed = white and promo:upper() or promo:lower() end
    g2[to] = placed
    local kc = white and "k" or "K"
    for sq, ch in pairs(g2) do
        if ch == kc then
            if attacks(g2, to, placed, sq) then b += capMode and 30 or 80 end
            break
        end
    end
    return b * mult
end

local function pickAggressive(cands, g, side)
    local white = side == "w"
    local function ev(c)
        if c.mate then
            local m = white and c.mate or -c.mate
            if m > 0 then return 100000 - m * 100 end
            return -100000 - m * 100
        end
        local cp = c.cp or 0
        return white and cp or -cp
    end
    local best = -math.huge
    for _, c in ipairs(cands) do best = math.max(best, ev(c)) end
    if cfg.style == 4 then
        -- se existe mate para mim, joga o mais curto
        local mp, mb = nil, math.huge
        for _, c in ipairs(cands) do
            if c.mate then
                local m = white and c.mate or -c.mate
                if m > 0 and m < mb then mp, mb = c.mv, m end
            end
        end
        if mp then return mp end
    end
    local pick, pb, pe = nil, -math.huge, -math.huge
    for _, c in ipairs(cands) do
        local v = ev(c)
        if v >= best - TOL[cfg.style] then
            local b = bonus(g, c.mv, white, MULT[cfg.style])
            if b > pb or (b == pb and v > pe) then pick, pb, pe = c.mv, b, v end
        end
    end
    return pick
end

local function getStyled(fen, side, pl, tick)
    if cfg.style == 0 then return getBest(fen, tick) end
    if not http then return nil, "executor sem request" end
    local key = fen .. "|" .. cfg.style
    local cached = moveCache[key]
    if cached then return cached.mv, nil, "cache", 0, cached.ev end
    local cands, fin = nil, false
    task.spawn(function()
        cands = lichess(fen, 5)
        fin = true
    end)
    local t0 = os.clock()
    while not fin and os.clock() - t0 < cfg.timeout * 0.5 do
        if tick then tick(os.clock() - t0) end
        task.wait(0.05)
    end
    local mv = cands and pickAggressive(cands, parseGrid(pl), side)
    if not mv then return getBest(fen, tick) end
    local ev = nil
    for _, c in ipairs(cands) do
        if c.mv == mv then ev = {cp = c.cp, mate = c.mate} end
    end
    moveCache[key] = {mv = mv, ev = ev}
    return mv, nil, LABEL[cfg.style] or "estilo", os.clock() - t0, ev
end

local function clearMarks()
    for _, m in ipairs(marks) do pcall(function() m:Destroy() end) end
    marks = {}
end

local function mark(t, name, color)
    local sq = t.sq[name]
    if not sq then return end
    local p = Instance.new("Part")
    p.Anchored = true
    p.CanCollide = false
    p.CanQuery = false
    p.CanTouch = false
    p.CastShadow = false
    p.Size = Vector3.new(sq.Size.X * 0.9, 0.15, sq.Size.Z * 0.9)
    p.CFrame = sq.CFrame + Vector3.new(0, 0.12, 0)
    p.Color = color
    p.Material = Enum.Material.Neon
    p.Transparency = 0.4
    p.Parent = ws
    table.insert(marks, p)
end

getgenv().CH = {
    cfg = cfg,
    getTables = getTables,
    readBoard = readBoard,
    detectSide = detectSide,
    getStyled = getStyled,
    mark = mark,
    clearMarks = clearMarks,
}

pcall(function()
    cr(game:GetService("StarterGui")):SetCore("SendNotification", {Title = "ChessHelper", Text = "parte 1 ok", Duration = 4})
end)

-- ================= interface =================

local function cr(x)
    if cloneref then
        local ok, r = pcall(cloneref, x)
        if ok and r then return r end
    end
    return x
end

if getgenv().ChessHelperCleanup then pcall(getgenv().ChessHelperCleanup) end

local Players = cr(game:GetService("Players"))
local UIS = cr(game:GetService("UserInputService"))

local function notify(t)
    pcall(function()
        cr(game:GetService("StarterGui")):SetCore("SendNotification", {Title = "ChessHelper", Text = t, Duration = 4})
    end)
end

local CH = getgenv().CH
if not CH then
    notify("rode a parte 1 primeiro")
    return
end

local cfg = CH.cfg
local Http = cr(game:GetService("HttpService"))

-- salva e carrega suas escolhas (lado, estilo e ritmo)
local FILE = "ChessHelper_cfg.json"
local function saveCfg()
    if not writefile then return end
    pcall(function()
        writefile(FILE, Http:JSONEncode({side = cfg.side or "", style = cfg.style, timeout = cfg.timeout}))
    end)
end
pcall(function()
    if readfile and isfile and isfile(FILE) then
        local d = Http:JSONDecode(readfile(FILE))
        if d.side == "w" or d.side == "b" then cfg.side = d.side end
        if type(d.style) == "number" and d.style >= 0 and d.style <= 4 then cfg.style = d.style end
        if type(d.timeout) == "number" and d.timeout >= 3 and d.timeout <= 15 then cfg.timeout = d.timeout end
    end
end)

local conns = {}
local busy, lastFEN, alive = false, "", true

local C_BASE = Color3.fromRGB(48, 48, 56)
local C_SEL = Color3.fromRGB(70, 100, 190)
local C_TXT = Color3.fromRGB(235, 235, 235)

local function rnd(o, r) Instance.new("UICorner", o).CornerRadius = r end

local function drag(obj, onTap)
    local on, st, sp, moved = false, nil, nil, false
    table.insert(conns, obj.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then
            on, moved, st, sp = true, false, i.Position, obj.Position
        end
    end))
    table.insert(conns, UIS.InputChanged:Connect(function(i)
        if on and (i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseMovement) then
            local d = i.Position - st
            if d.Magnitude > 6 then moved = true end
            if moved then obj.Position = UDim2.new(sp.X.Scale, sp.X.Offset + d.X, sp.Y.Scale, sp.Y.Offset + d.Y) end
        end
    end))
    table.insert(conns, UIS.InputEnded:Connect(function(i)
        if on and (i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1) then
            on = false
            if not moved and onTap then onTap() end
        end
    end))
end

local gui = Instance.new("ScreenGui")
gui.Name = "ChessHelper"
gui.ResetOnSpawn = false
gui.DisplayOrder = 999
gui.IgnoreGuiInset = true
local lp = Players.LocalPlayer
local pg = lp and (lp:FindFirstChildOfClass("PlayerGui") or lp:WaitForChild("PlayerGui", 10))
if pg then
    gui.Parent = pg
else
    pcall(function() gui.Parent = (gethui and gethui()) or game:GetService("CoreGui") end)
end

local frame

-- botao flutuante no meio da tela
local fab = Instance.new("TextButton")
fab.Name = "ChessFab"
fab.AnchorPoint = Vector2.new(0.5, 0.5)
fab.Size = UDim2.fromOffset(52, 52)
fab.Position = UDim2.new(0.5, 0, 0.5, 0)
fab.BackgroundColor3 = C_SEL
fab.TextColor3 = C_TXT
fab.Font = Enum.Font.GothamBold
fab.TextSize = 20
fab.Text = "C"
fab.BorderSizePixel = 0
fab.ZIndex = 10
fab.Parent = gui
rnd(fab, UDim.new(1, 0))
drag(fab, function() if frame then frame.Visible = not frame.Visible end end)
notify("botao criado")

frame = Instance.new("Frame")
frame.Size = UDim2.fromOffset(260, 250)
frame.Position = UDim2.new(0, 20, 0.15, 0)
frame.BackgroundColor3 = Color3.fromRGB(28, 28, 32)
frame.BorderSizePixel = 0
frame.Active = true
frame.Parent = gui
rnd(frame, UDim.new(0, 8))
drag(frame, nil)

local status = Instance.new("TextLabel")
status.Size = UDim2.new(1, -44, 0, 40)
status.Position = UDim2.fromOffset(8, 4)
status.BackgroundTransparency = 1
status.TextColor3 = C_TXT
status.Font = Enum.Font.GothamMedium
status.TextSize = 13
status.TextWrapped = true
status.TextXAlignment = Enum.TextXAlignment.Left
status.Text = "pronto"
status.Parent = frame

local function btn(parent, text, y, cb)
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(1, 0, 0, 28)
    b.Position = UDim2.fromOffset(0, y)
    b.BackgroundColor3 = C_BASE
    b.TextColor3 = C_TXT
    b.Font = Enum.Font.Gotham
    b.TextSize = 13
    b.Text = text
    b.BorderSizePixel = 0
    b.Parent = parent
    rnd(b, UDim.new(0, 6))
    table.insert(conns, b.MouseButton1Click:Connect(function() task.spawn(cb, b) end))
    return b
end

local closeB = Instance.new("TextButton")
closeB.Size = UDim2.fromOffset(24, 24)
closeB.Position = UDim2.new(1, -32, 0, 8)
closeB.BackgroundColor3 = C_BASE
closeB.TextColor3 = C_TXT
closeB.Font = Enum.Font.GothamBold
closeB.TextSize = 13
closeB.Text = "x"
closeB.BorderSizePixel = 0
closeB.Parent = frame
rnd(closeB, UDim.new(0, 6))
table.insert(conns, closeB.MouseButton1Click:Connect(function()
    if getgenv().ChessHelperCleanup then getgenv().ChessHelperCleanup() end
end))

-- abas
local tabBar = Instance.new("Frame")
tabBar.Size = UDim2.new(1, -16, 0, 26)
tabBar.Position = UDim2.fromOffset(8, 48)
tabBar.BackgroundTransparency = 1
tabBar.Parent = frame

local tabDefs = {{"inicio", "Início"}, {"team", "Team"}, {"jogadas", "Jogadas"}, {"mais", "Informações"}}
local pages, tabBtns = {}, {}

local function showPage(key)
    for k, p in pairs(pages) do p.Visible = (k == key) end
    for k, b in pairs(tabBtns) do b.BackgroundColor3 =
