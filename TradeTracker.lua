-- Trade Tracker: a small movable window listing everyone you traded in the last N minutes
-- (5 by default, set in Options -> AddOns -> Trade Tracker), oldest first, class colored,
-- with completed/cancelled. A player traded (completed) more than once gets an orange
-- "x2"/"x3". The window only shows while the list has trades. Click a name to target them.
-- The row of your current target glows gold (and the window border turns gold), so you see
-- at a glance that you already traded the player you're about to trade.
--
-- Detection (same pattern as OneForAll on Forever): TRADE_SHOW names the partner (unit "NPC"),
-- UI_INFO_MESSAGE ERR_TRADE_COMPLETE marks it completed; a trade that closes without that
-- message within a second counts as cancelled.
--
-- Targeting is protected, so each row is a secure button running a /targetexact macro.
-- Secure buttons can't change in combat: during combat the list is frozen (only the ages tick)
-- and catches up when combat ends.

local DEFAULT_MINUTES = 5
local ROW_H = 16
local WIDTH = 240

local db
local current           -- the open trade: { name, class }
local rows = {}         -- secure row buttons
local dirty = false     -- list changed during combat; rebuild when it ends

local function msg(text)
	DEFAULT_CHAT_FRAME:AddMessage("|cffffd200Trade Tracker|r " .. text)
end

-- Lua errors are hidden on Forever: print them instead of failing silently.
local function guard(where, fn)
	return function(...)
		local ok, err = pcall(fn, ...)
		if not ok then
			msg("|cffff6060error in " .. where .. ":|r " .. tostring(err))
		end
	end
end

-- Values the client marks secret can't be used; treat them as missing.
local function str(v)
	if type(v) ~= "string" or v == "" or (issecretvalue and issecretvalue(v)) then
		return nil
	end
	return v
end

local function windowSeconds()
	return (db and tonumber(db.minutes) or DEFAULT_MINUTES) * 60
end

-- Forever names are "First Surname"; the client may hand the surname where the realm goes.
local function unitFullName(unit)
	local name, second = UnitName(unit)
	name, second = str(name), str(second)
	if name and second then
		return name .. " " .. second
	end
	return name
end

-- Same player? Tolerates one side missing the surname.
local function sameName(a, b)
	if not a or not b then
		return false
	end
	if a == b then
		return true
	end
	local fa, sa = a:match("^(%S+)%s*(.*)$")
	local fb, sb = b:match("^(%S+)%s*(.*)$")
	return fa == fb and (sa == "" or sb == "")
end

local function partner()
	local name, second = UnitName("NPC")
	name, second = str(name), str(second)
	if not name and TradeFrameRecipientNameText then
		name = str(TradeFrameRecipientNameText:GetText())
	end
	if not name then
		return nil
	end
	if second then
		name = name .. " " .. second
	end
	local _, class = UnitClass("NPC")
	return name, str(class)
end

-- Same name forms Spy found to work on Forever, each tried only while nothing is targeted.
local function targetMacro(name)
	local first, second = name:match("^(%S+)%s+(.+)$")
	if not first then
		return "/cleartarget\n/targetexact " .. name
	end
	return table.concat({
		"/cleartarget",
		"/targetexact " .. first .. " " .. second,
		"/targetexact [noexists] " .. first .. "-" .. second,
		"/targetexact [noexists] " .. first,
		"/target [noexists] " .. first .. " " .. second,
	}, "\n")
end

local function classColor(class)
	local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
	if c then
		return c.r, c.g, c.b
	end
	return 1, 1, 1
end

local function ago(seconds)
	if seconds < 60 then
		return seconds .. "s"
	end
	return ("%dm %02ds"):format(math.floor(seconds / 60), seconds % 60)
end

-- Window -------------------------------------------------------------------------------

local frame = CreateFrame("Frame", "TradeTrackerFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
frame:SetSize(WIDTH, 60)
frame:SetFrameStrata("MEDIUM")
frame:SetClampedToScreen(true)
frame:SetMovable(true)
frame:EnableMouse(true)
frame:RegisterForDrag("LeftButton")
frame:Hide()
if frame.SetBackdrop then
	frame:SetBackdrop({
		bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
		edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
		tile = true, tileSize = 16, edgeSize = 14,
		insets = { left = 3, right = 3, top = 3, bottom = 3 },
	})
	frame:SetBackdropColor(0, 0, 0, 0.8)
	frame:SetBackdropBorderColor(0.6, 0.6, 0.6, 1)
end

local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
title:SetPoint("TOPLEFT", 10, -9)
title:SetText("Trade Tracker")

local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
close:SetSize(22, 22)
close:SetPoint("TOPRIGHT", -2, -2)
close:SetScript("OnClick", function()
	if not InCombatLockdown() then
		frame:Hide() -- comes back at the next trade, or with /trt
	end
end)

local function savePosition()
	local point, _, relPoint, x, y = frame:GetPoint(1)
	db.pos = { point, relPoint, x, y }
end

frame:SetScript("OnDragStart", function(self)
	if not InCombatLockdown() then
		self:StartMoving()
	end
end)
frame:SetScript("OnDragStop", guard("move", function(self)
	self:StopMovingOrSizing()
	savePosition()
end))

local function restorePosition()
	frame:ClearAllPoints()
	local p = db.pos
	if type(p) == "table" and p[1] then
		frame:SetPoint(p[1], UIParent, p[2], p[3], p[4])
	else
		frame:SetPoint("CENTER", UIParent, "CENTER", 300, 100)
	end
end

local function getRow(i)
	local row = rows[i]
	if row then
		return row
	end
	row = CreateFrame("Button", "TradeTrackerRow" .. i, frame, "SecureActionButtonTemplate")
	row:SetSize(WIDTH - 14, ROW_H)
	row:SetPoint("TOPLEFT", 7, -28 - (i - 1) * ROW_H)
	row:RegisterForClicks("LeftButtonDown", "LeftButtonUp")
	row:SetAttribute("type1", "macro")
	local hl = row:CreateTexture(nil, "HIGHLIGHT")
	hl:SetAllPoints()
	hl:SetColorTexture(1, 1, 1, 0.12)
	-- Target glow: gold tint plus a 2px gold border. Textures, so it can change in combat.
	row.glow = {}
	local fill = row:CreateTexture(nil, "BACKGROUND")
	fill:SetAllPoints()
	fill:SetColorTexture(1, 0.8, 0.2, 0.22)
	table.insert(row.glow, fill)
	for _, side in ipairs({ { "TOPLEFT", "TOPRIGHT", nil, 2 }, { "BOTTOMLEFT", "BOTTOMRIGHT", nil, 2 },
		{ "TOPLEFT", "BOTTOMLEFT", 2, nil }, { "TOPRIGHT", "BOTTOMRIGHT", 2, nil } }) do
		local edge = row:CreateTexture(nil, "BORDER")
		edge:SetColorTexture(1, 0.82, 0.2, 1)
		edge:SetPoint(side[1])
		edge:SetPoint(side[2])
		if side[3] then edge:SetWidth(side[3]) end
		if side[4] then edge:SetHeight(side[4]) end
		table.insert(row.glow, edge)
	end
	for _, t in ipairs(row.glow) do
		t:Hide()
	end
	row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	row.name:SetPoint("LEFT", 3, 0)
	row.name:SetWidth(120)
	row.name:SetJustifyH("LEFT")
	row.name:SetWordWrap(false)
	row.count = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	row.count:SetPoint("LEFT", row.name, "RIGHT", 2, 0)
	row.count:SetTextColor(1, 0.5, 0)
	row.status = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	row.status:SetPoint("RIGHT", -51, 0)
	row.age = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	row.age:SetPoint("RIGHT", -3, 0)
	row:SetScript("OnEnter", function(self)
		if self.playerName then
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText("Click to target " .. self.playerName, 1, 1, 1)
			GameTooltip:Show()
		end
	end)
	row:SetScript("OnLeave", function()
		GameTooltip:Hide()
	end)
	rows[i] = row
	return row
end

-- Glow the row(s) of the current target. Only textures and colors: safe in combat.
local targetRows = 0
local function updateHighlight()
	local target = UnitExists("target") and UnitIsPlayer("target") and unitFullName("target") or nil
	local traded = false
	targetRows = 0
	for _, row in ipairs(rows) do
		local on = row:IsShown() and sameName(row.playerName, target)
		for _, t in ipairs(row.glow) do
			t:SetShown(on)
		end
		if on then
			targetRows = targetRows + 1
			traded = traded or row.completed
		end
	end
	if frame.SetBackdropBorderColor then
		if traded then
			frame:SetBackdropBorderColor(1, 0.82, 0.2, 1)
		else
			frame:SetBackdropBorderColor(0.6, 0.6, 0.6, 1)
		end
	end
	return targetRows > 0
end

-- Ages only: safe in combat.
local function updateAges()
	local now = time()
	for i, t in ipairs(db.trades) do
		if rows[i] and rows[i]:IsShown() then
			rows[i].age:SetText(ago(math.max(0, now - t.at)))
		end
	end
end

-- Rebuilds the rows and shows/hides the window. Touches secure frames, so out of combat only.
local function rebuild(show)
	if InCombatLockdown() then
		dirty = true
		return
	end
	dirty = false
	local now, limit = time(), windowSeconds()
	for i = #db.trades, 1, -1 do
		if now - (db.trades[i].at or 0) > limit then
			table.remove(db.trades, i)
		end
	end
	local seen = {}
	for i, t in ipairs(db.trades) do
		local row = getRow(i)
		row.playerName = t.name
		row.completed = t.status == "completed"
		local macro = targetMacro(t.name)
		if row:GetAttribute("macrotext") ~= macro then
			row:SetAttribute("macrotext", macro)
		end
		row.name:SetText(t.name)
		row.name:SetTextColor(classColor(t.class))
		local n = ""
		if t.status == "completed" then
			seen[t.name] = (seen[t.name] or 0) + 1
			if seen[t.name] > 1 then
				n = "x" .. seen[t.name]
			end
			row.status:SetText("Completed")
			row.status:SetTextColor(0.3, 1, 0.3)
		else
			row.status:SetText("Cancelled")
			row.status:SetTextColor(0.6, 0.6, 0.6)
		end
		row.count:SetText(n)
		row:Show()
	end
	for i = #db.trades + 1, #rows do
		rows[i]:Hide()
		rows[i].playerName = nil
	end
	frame:SetHeight(36 + #db.trades * ROW_H)
	if #db.trades == 0 then
		frame:Hide()
	elseif show then
		frame:Show()
	end
	updateAges()
	updateHighlight()
end

local elapsed = 0
frame:SetScript("OnUpdate", function(_, dt)
	if targetRows > 0 then
		local a = 0.55 + 0.45 * math.sin(GetTime() * 5)
		for _, row in ipairs(rows) do
			if row.glow[1]:IsShown() then
				for _, t in ipairs(row.glow) do
					t:SetAlpha(a)
				end
			end
		end
	end
	elapsed = elapsed + dt
	if elapsed < 1 then
		return
	end
	elapsed = 0
	local ok, err = pcall(function()
		if InCombatLockdown() then
			updateAges()
		else
			rebuild(false)
		end
	end)
	if not ok then
		frame:SetScript("OnUpdate", nil)
		msg("|cffff6060error in refresh:|r " .. tostring(err))
	end
end)

-- Options -> AddOns -> Trade Tracker ----------------------------------------------------

local function buildOptions()
	local panel = CreateFrame("Frame")
	panel.name = "Trade Tracker"

	local header = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
	header:SetPoint("TOPLEFT", 16, -16)
	header:SetText("Trade Tracker")

	local label = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	label:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -20)
	label:SetText("Show trades from the last")

	local box = CreateFrame("EditBox", "TradeTrackerMinutesBox", panel, "InputBoxTemplate")
	box:SetSize(40, 20)
	box:SetPoint("LEFT", label, "RIGHT", 12, 0)
	box:SetAutoFocus(false)
	box:SetNumeric(true)
	box:SetMaxLetters(3)
	box:SetJustifyH("CENTER")

	local unit = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	unit:SetPoint("LEFT", box, "RIGHT", 8, 0)
	unit:SetText("minutes (default 5)")

	local note = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
	note:SetPoint("TOPLEFT", label, "BOTTOMLEFT", 0, -14)
	note:SetText("Press Enter or click elsewhere to save. Click a name in the window to target that player.")

	local function apply(self)
		local n = tonumber(self:GetText())
		if n and n >= 1 then
			db.minutes = math.floor(n)
			rebuild(false)
		end
		self:SetText(tostring(db.minutes))
		self:ClearFocus()
	end
	box:SetScript("OnEnterPressed", guard("options", apply))
	box:SetScript("OnEditFocusLost", guard("options", apply))
	box:SetScript("OnEscapePressed", function(self)
		self:SetText(tostring(db.minutes))
		self:ClearFocus()
	end)
	panel:SetScript("OnShow", function()
		box:SetText(tostring(db.minutes))
	end)

	if Settings and Settings.RegisterCanvasLayoutCategory then
		local category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
		Settings.RegisterAddOnCategory(category)
	elseif InterfaceOptions_AddCategory then
		InterfaceOptions_AddCategory(panel)
	end
end

-- Trades --------------------------------------------------------------------------------

local function record(trade, status)
	if not trade or trade.done then
		return
	end
	trade.done = true
	if not trade.name then
		return
	end
	table.insert(db.trades, { name = trade.name, class = trade.class, status = status, at = time() })
	rebuild(true)
end

local function readPartner()
	if current and not current.name then
		current.name, current.class = partner()
	end
end

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
events:RegisterEvent("PLAYER_TARGET_CHANGED")
for _, e in ipairs({ "TRADE_SHOW", "TRADE_ACCEPT_UPDATE", "TRADE_PLAYER_ITEM_CHANGED", "TRADE_TARGET_ITEM_CHANGED",
	"TRADE_MONEY_CHANGED", "TRADE_CLOSED", "UI_INFO_MESSAGE", "UI_ERROR_MESSAGE" }) do
	pcall(events.RegisterEvent, events, e)
end

events:SetScript("OnEvent", guard("event", function(_, event, a, b)
	if event == "ADDON_LOADED" then
		if a ~= "TradeTracker" then
			return
		end
		TradeTrackerDB = TradeTrackerDB or {}
		db = TradeTrackerDB
		db.trades = db.trades or {}
		db.minutes = tonumber(db.minutes) or DEFAULT_MINUTES
		db.shown = nil -- old setting: the window now shows itself whenever there are trades
		restorePosition()
		buildOptions()
		rebuild(true)
		return
	end
	if not db then
		return
	end
	if event == "PLAYER_TARGET_CHANGED" then
		-- Targeting someone already in the list brings the window back if you closed it.
		if frame:IsShown() or InCombatLockdown() then
			updateHighlight()
		else
			rebuild(false)
			if updateHighlight() then
				frame:Show()
			end
		end
	elseif event == "PLAYER_REGEN_ENABLED" then
		if dirty then
			rebuild(true)
		end
	elseif event == "TRADE_SHOW" then
		current = {}
		current.name, current.class = partner()
	elseif event == "TRADE_CLOSED" then
		local trade = current
		-- "Trade complete." arrives right after the close; no message within a second = cancelled.
		C_Timer.After(1, guard("close", function()
			record(trade, "cancelled")
		end))
	elseif event == "UI_INFO_MESSAGE" or event == "UI_ERROR_MESSAGE" then
		local text = str(b) or str(a)
		if text == (ERR_TRADE_COMPLETE or "Trade complete.") then
			readPartner()
			record(current, "completed")
		elseif text == (ERR_TRADE_CANCELLED or "Trade cancelled.") then
			readPartner()
			record(current, "cancelled")
		end
	else
		readPartner()
	end
end))

SLASH_TRADETRACKER1 = "/trt"
SLASH_TRADETRACKER2 = "/tradetracker"
SlashCmdList.TRADETRACKER = guard("command", function(input)
	local cmd = (input or ""):lower():match("^%s*(%S*)")
	if InCombatLockdown() then
		msg("can't change the window in combat.")
	elseif cmd == "clear" then
		wipe(db.trades)
		rebuild(false)
		msg("list cleared.")
	elseif cmd == "reset" then
		db.pos = nil
		restorePosition()
		msg("window moved back to the middle.")
	elseif cmd == "" then
		if frame:IsShown() then
			frame:Hide()
		else
			rebuild(true)
			if not frame:IsShown() then
				msg(("no trades in the last %d minutes."):format(db.minutes))
			end
		end
	else
		msg("/trt - show/hide the window, /trt clear - empty the list, /trt reset - move the window back to the middle. Time window: Options > AddOns > Trade Tracker.")
	end
end)
