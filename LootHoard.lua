----------------------------------------------------------------------
-- LootHoard
-- Tracks epic+ item drops in raid instances and who receives them.
-- Data persists across sessions via SavedVariables.
----------------------------------------------------------------------

local addonName, ns = ...

-- SavedVariable (initialized in ADDON_LOADED)
LootHoardDB = LootHoardDB or {}

----------------------------------------------------------------------
-- Constants
----------------------------------------------------------------------
local EPIC_QUALITY     = 4   -- Enum.ItemQuality.Epic
local LOOT_THRESHOLD   = EPIC_QUALITY
local MAX_LOG_DISPLAY = 200
local HEADER_HEIGHT   = 24
local ROW_HEIGHT      = 22
local WINDOW_WIDTH    = 780
local WINDOW_HEIGHT   = 520

-- Class colours (fallback table – works even without RAID_CLASS_COLORS)
local CLASS_COLOURS = {
    ["DEATHKNIGHT"] = {r=0.77, g=0.12, b=0.23},
    ["DEMONHUNTER"] = {r=0.64, g=0.19, b=0.79},
    ["DRUID"]       = {r=1.00, g=0.49, b=0.04},
    ["EVOKER"]      = {r=0.20, g=0.58, b=0.50},
    ["HUNTER"]      = {r=0.67, g=0.83, b=0.45},
    ["MAGE"]        = {r=0.25, g=0.78, b=0.92},
    ["MONK"]        = {r=0.00, g=1.00, b=0.60},
    ["PALADIN"]     = {r=0.96, g=0.55, b=0.73},
    ["PRIEST"]      = {r=1.00, g=1.00, b=1.00},
    ["ROGUE"]       = {r=1.00, g=0.96, b=0.41},
    ["SHAMAN"]      = {r=0.00, g=0.44, b=0.87},
    ["WARLOCK"]     = {r=0.53, g=0.53, b=0.93},
    ["WARRIOR"]     = {r=0.78, g=0.61, b=0.43},
}

----------------------------------------------------------------------
-- Utility helpers
----------------------------------------------------------------------

--- Return a colour‑coded player name if we know their class.
local function ColourByClass(name, class)
    if class and CLASS_COLOURS[class] then
        local c = CLASS_COLOURS[class]
        return string.format("|cff%02x%02x%02x%s|r",
            c.r * 255, c.g * 255, c.b * 255, name)
    end
    return name
end

--- Get Instance Difficulty
local function GetCurrentInstanceDifficulty()
   local name, instanceType, difficultyID, difficultyName  = GetInstanceInfo()
   if instanceType == "raid" then
      return difficultyName
   end
   return nil
end

--- Get the raid name the player is in. 
local function GetCurrentInstanceName()
    local name, instanceType = GetInstanceInfo()
    --if instanceType == "raid" or instanceType == "party" or instanceType == "scenario" then
	if instanceType == "raid" then
        return name
    end
    return nil
end

--- Timestamp formatted for display.
local function Timestamp()
    return date("%Y-%m-%d %H:%M:%S")
end

--- Short date for the log window.
local function ShortDate()
    return date("%m/%d %H:%M")
end

----------------------------------------------------------------------
-- Core data operations
----------------------------------------------------------------------

local function EnsureDB()
    if not LootHoardDB then LootHoardDB = {} end
    if not LootHoardDB.loot then LootHoardDB.loot = {} end
    if not LootHoardDB.settings then
        LootHoardDB.settings = {
            trackBOE       = true,
            minQuality     = EPIC_QUALITY,
            showMinimap    = true,
        }
    end
    if LootHoardDB.settings.showMinimap == nil then
        LootHoardDB.settings.showMinimap = true
    end
end

local function RecordLoot(itemLink, itemName, itemQuality, looterName, looterClass, raidName, raidDifficulty, bossName)
    EnsureDB()
    local entry = {
        itemLink    = itemLink,
        itemName    = itemName,
        quality     = itemQuality,
        looter      = looterName,
        class       = looterClass,
        raid        = raidName or "raid_unknown",
		difficulty  = raidDifficulty or "difficulty_unknown",
        boss        = bossName or "boss_unknown",
        timestamp   = Timestamp(),
        time        = time(),
    }
    table.insert(LootHoardDB.loot, 1, entry) -- newest first
    return entry
end

local function DeleteEntry(index)
    EnsureDB()
    if LootHoardDB.loot[index] then
        table.remove(LootHoardDB.loot, index)
        return true
    end
    return false
end

local function ClearAllData()
    EnsureDB()
    wipe(LootHoardDB.loot)
end

--- Return a filtered view of the loot table.
local function FilterLoot(raidFilter, playerFilter, searchText)
    EnsureDB()
    local results = {}
    for i, entry in ipairs(LootHoardDB.loot) do
        local dominated = true
        if raidFilter and raidFilter ~= "" and entry.raid ~= raidFilter then
            dominated = false
        end
        if dominated and playerFilter and playerFilter ~= "" then
            if entry.looter:lower():find(playerFilter:lower(), 1, true) == nil then
                dominated = false
            end
        end
        if dominated and searchText and searchText ~= "" then
            local lowerSearch = searchText:lower()
            if not (entry.itemName:lower():find(lowerSearch, 1, true)
                    or entry.looter:lower():find(lowerSearch, 1, true)
                    or entry.boss:lower():find(lowerSearch, 1, true)) then
                dominated = false
            end
        end
        if dominated then
            results[#results + 1] = { index = i, entry = entry }
        end
        if #results >= MAX_LOG_DISPLAY then break end
    end
    return results
end

--- Build a set of unique raid names for the filter dropdown.
local function GetUniqueRaids()
    EnsureDB()
    local seen, list = {}, {}
    for _, entry in ipairs(LootHoardDB.loot) do
        if not seen[entry.raid] then
            seen[entry.raid] = true
            list[#list + 1] = entry.raid
        end
    end
    table.sort(list)
    return list
end

----------------------------------------------------------------------
-- Last boss tracking (for attributing loot to a boss)
----------------------------------------------------------------------
local lastBossName = "Trash"

----------------------------------------------------------------------
-- GUI
----------------------------------------------------------------------
local MainFrame, ScrollChild, rows
local activeFilter = { raid = nil, player = nil, search = nil }

local function CreateMainFrame()
    if MainFrame then return end

    -- Main window
    MainFrame = CreateFrame("Frame", "LootHoardFrame", UIParent, "BasicFrameTemplateWithInset")
    MainFrame:SetSize(WINDOW_WIDTH, WINDOW_HEIGHT)
    MainFrame:SetPoint("CENTER")
    MainFrame:SetMovable(true)
    MainFrame:SetResizable(true)
    MainFrame:EnableMouse(true)
    MainFrame:RegisterForDrag("LeftButton")
    MainFrame:SetScript("OnDragStart", MainFrame.StartMoving)
    MainFrame:SetScript("OnDragStop", MainFrame.StopMovingOrSizing)
    MainFrame:SetClampedToScreen(true)
    MainFrame.TitleText:SetText("LootHoard")
    MainFrame:Hide()

    -- Make it closeable with Escape
    tinsert(UISpecialFrames, "LootHoardFrame")

    ----------------------------------------------------------------
    -- Top bar: buttons
    ----------------------------------------------------------------
    local topBar = CreateFrame("Frame", nil, MainFrame)
    topBar:SetPoint("TOPLEFT", MainFrame.InsetBg or MainFrame, "TOPLEFT", 8, -6)
    topBar:SetPoint("TOPRIGHT", MainFrame.InsetBg or MainFrame, "TOPRIGHT", -8, -6)
    topBar:SetHeight(30)

    -- Clear data button
    local clearBtn = CreateFrame("Button", nil, topBar, "UIPanelButtonTemplate")
    clearBtn:SetSize(90, 22)
    clearBtn:SetPoint("RIGHT", topBar, "RIGHT", 0, 0)
    clearBtn:SetText("Clear All")
    clearBtn:SetScript("OnClick", function()
        StaticPopup_Show("LH_CONFIRM_CLEAR")
    end)

    -- Export button
    local exportBtn = CreateFrame("Button", nil, topBar, "UIPanelButtonTemplate")
    exportBtn:SetSize(80, 22)
    exportBtn:SetPoint("RIGHT", clearBtn, "LEFT", -6, 0)
    exportBtn:SetText("Export")
    exportBtn:SetScript("OnClick", function()
        ns.ShowExportWindow()
    end)

    ----------------------------------------------------------------
    -- Column headers
    ----------------------------------------------------------------
    local headerFrame = CreateFrame("Frame", nil, MainFrame)
    headerFrame:SetPoint("TOPLEFT", topBar, "BOTTOMLEFT", 0, -4)
    headerFrame:SetPoint("TOPRIGHT", topBar, "BOTTOMRIGHT", 0, -4)
    headerFrame:SetHeight(HEADER_HEIGHT)

    local headers = { "Time", "Item", "Looter", "Boss", "Difficulty" }
    local widths  = { 80, 240, 120, 160, 100, 80 }
    local xOff = 0
    for i, label in ipairs(headers) do
        local hdr = headerFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        hdr:SetPoint("TOPLEFT", headerFrame, "TOPLEFT", xOff + 4, -4)
        hdr:SetWidth(widths[i])
        hdr:SetJustifyH("LEFT")
        hdr:SetText("|cffcccccc" .. label .. "|r")
        xOff = xOff + widths[i]
    end

    -- Thin divider
    local divider = headerFrame:CreateTexture(nil, "ARTWORK")
    divider:SetHeight(1)
    divider:SetColorTexture(0.4, 0.4, 0.4, 0.6)
    divider:SetPoint("BOTTOMLEFT", headerFrame, "BOTTOMLEFT", 0, 0)
    divider:SetPoint("BOTTOMRIGHT", headerFrame, "BOTTOMRIGHT", 0, 0)

    ----------------------------------------------------------------
    -- Scroll frame for loot rows
    ----------------------------------------------------------------
    local scrollFrame = CreateFrame("ScrollFrame", "LHScrollFrame", MainFrame, "UIPanelScrollFrameTemplate")
    scrollFrame:SetPoint("TOPLEFT", headerFrame, "BOTTOMLEFT", 0, -2)
    scrollFrame:SetPoint("BOTTOMRIGHT", MainFrame, "BOTTOMRIGHT", -28, 10)

    ScrollChild = CreateFrame("Frame", nil, scrollFrame)
    ScrollChild:SetWidth(scrollFrame:GetWidth())
    ScrollChild:SetHeight(1) -- updated dynamically
    scrollFrame:SetScrollChild(ScrollChild)

    rows = {}
end

--- Create or recycle a single row frame.
local function GetRow(index)
    if rows[index] then return rows[index] end

    local widths = { 80, 240, 120, 160, 140, 80 }
    local row = CreateFrame("Button", nil, ScrollChild)
    row:SetHeight(ROW_HEIGHT)
    row:SetPoint("TOPLEFT", ScrollChild, "TOPLEFT", 0, -((index - 1) * ROW_HEIGHT))
    row:SetPoint("RIGHT", ScrollChild, "RIGHT", 0, 0)

    -- Highlight
    local highlight = row:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints()
    highlight:SetColorTexture(1, 1, 1, 0.05)

    -- Alternating background
    if index % 2 == 0 then
        local bg = row:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0, 0, 0, 0.15)
    end

    -- Columns
    row.cols = {}
    local xOff = 0
    for c = 1, 5 do
        local fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetPoint("LEFT", row, "LEFT", xOff + 4, 0)
        fs:SetWidth(widths[c])
        fs:SetJustifyH("LEFT")
        row.cols[c] = fs
        xOff = xOff + widths[c]
    end

    -- Tooltip on item hover (column 2)
    row:EnableMouse(true)
    row:SetScript("OnEnter", function(self)
        if self.itemLink then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetHyperlink(self.itemLink)
            GameTooltip:Show()
        end
    end)
    row:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    -- Right-click to delete entry
    row:RegisterForClicks("RightButtonUp")
    row:SetScript("OnClick", function(self, button)
        if button == "RightButton" and self.dataIndex then
            if IsShiftKeyDown() then
                DeleteEntry(self.dataIndex)
                ns.RefreshLootDisplay()
            end
        end
    end)

    rows[index] = row
    return row
end

--- Refresh the scrollable loot list.
function ns.RefreshLootDisplay()
    if not MainFrame or not MainFrame:IsShown() then return end

    local filtered = FilterLoot(activeFilter.raid, activeFilter.player, activeFilter.search)

    -- Hide all existing rows first
    for _, row in ipairs(rows) do
        row:Hide()
    end

    for i, data in ipairs(filtered) do
        local row = GetRow(i)
        local e = data.entry

        row.cols[1]:SetText(date("%m/%d %H:%M", e.time or 0))

        -- Item link (coloured by quality)
        row.cols[2]:SetText(e.itemLink or e.itemName)

        -- Looter (coloured by class)
        row.cols[3]:SetText(ColourByClass(e.looter, e.class))

        -- Boss
        row.cols[4]:SetText(e.boss or "")

        -- Raid
        row.cols[5]:SetText(e.difficulty or "")
		


        row.itemLink  = e.itemLink
        row.dataIndex = data.index
        row:Show()
    end

    ScrollChild:SetHeight(math.max(1, #filtered * ROW_HEIGHT))
end

----------------------------------------------------------------------
-- Export window (copyable text)
----------------------------------------------------------------------
function ns.ShowExportWindow()
    EnsureDB()
    if not ns.ExportFrame then
        local ef = CreateFrame("Frame", "LHExportFrame", UIParent, "BasicFrameTemplateWithInset")
        ef:SetSize(600, 400)
        ef:SetPoint("CENTER")
        ef:SetMovable(true)
        ef:EnableMouse(true)
        ef:RegisterForDrag("LeftButton")
        ef:SetScript("OnDragStart", ef.StartMoving)
        ef:SetScript("OnDragStop", ef.StopMovingOrSizing)
        ef:SetFrameStrata("DIALOG")
        ef.TitleText:SetText("Export Loot Data (Ctrl+A, Ctrl+C)")
        tinsert(UISpecialFrames, "LHExportFrame")

        local scrollFrame = CreateFrame("ScrollFrame", "LHExportScroll", ef, "UIPanelScrollFrameTemplate")
        scrollFrame:SetPoint("TOPLEFT", ef.InsetBg or ef, "TOPLEFT", 8, -8)
        scrollFrame:SetPoint("BOTTOMRIGHT", ef, "BOTTOMRIGHT", -28, 10)

        local editBox = CreateFrame("EditBox", "LHExportEditBox", scrollFrame)
        editBox:SetMultiLine(true)
        editBox:SetFontObject("ChatFontNormal")
        editBox:SetWidth(scrollFrame:GetWidth())
        editBox:SetAutoFocus(true)
        editBox:SetScript("OnEscapePressed", function() ef:Hide() end)
        scrollFrame:SetScrollChild(editBox)

        ef.editBox = editBox
        ns.ExportFrame = ef
    end

    -- Build CSV
    local lines = { "Date,Raid,Difficulty,Boss,Player,Item" }
    for _, entry in ipairs(LootHoardDB.loot) do
        local cleanItem = entry.itemName:gsub(",","") or "Unknown"
        local dateOnly = entry.timestamp and entry.timestamp:match("^(%d+%-%d+%-%d+)") or ""
        lines[#lines + 1] = string.format("%s,%s,%s,%s,%s,%s",
            dateOnly,
            entry.raid:gsub(",","") or "",
			entry.difficulty or "",
            entry.boss:gsub(",","") or "",
            entry.looter or "",
            cleanItem
        )
    end

    local text = table.concat(lines, "\n")
    ns.ExportFrame.editBox:SetText(text)
    ns.ExportFrame.editBox:HighlightText()
    ns.ExportFrame:Show()
end

----------------------------------------------------------------------
-- Confirmation popup
----------------------------------------------------------------------
StaticPopupDialogs["LH_CONFIRM_CLEAR"] = {
    text = "Are you sure you want to delete ALL recorded loot data?",
    button1 = "Yes",
    button2 = "No",
    OnAccept = function()
        ClearAllData()
        ns.RefreshLootDisplay()
        print("|cff00ccff[LootHoard]|r All loot data has been cleared.")
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

----------------------------------------------------------------------
-- Loot message parsing
----------------------------------------------------------------------

--- Determine item quality from a link using multiple methods.
local function GetQualityFromLink(itemLink)
    -- Method 1: C_Item API (works if item is cached)
    local _, _, quality = C_Item.GetItemInfo(itemLink)
    if quality then return quality end

    -- Method 2: GetItemQualityByID
    local itemID = itemLink:match("item:(%d+)")
    if itemID then
        local ok, q = pcall(C_Item.GetItemQualityByID, tonumber(itemID))
        if ok and q then return q end
    end

    -- Method 3: parse the colour code embedded in the link
    local hex = itemLink:match("|c(%x+)")
    if hex then
        hex = hex:lower()
        if hex:find("ff9d9d9d") then return 0 end -- Poor
        if hex:find("ffffffff") then return 1 end -- Common
        if hex:find("ff1eff00") then return 2 end -- Uncommon
        if hex:find("ff0070dd") then return 3 end -- Rare
        if hex:find("ffa335ee") then return 4 end -- Epic
        if hex:find("ffff8000") then return 5 end -- Legendary
        if hex:find("ffe6cc80") then return 6 end -- Artifact
        if hex:find("ff00ccff") then return 7 end -- Heirloom
    end

    return nil
end

--- Resolve a player's class from the raid roster.
local function ResolveClass(name)
    if not IsInRaid() then return nil end
    for i = 1, GetNumGroupMembers() do
        local rName, _, _, _, _, rClass = GetRaidRosterInfo(i)
        if rName then
            local short = rName:match("^(.-)%-") or rName
            if short == name then return rClass end
        end
    end
    return nil
end

----------------------------------------------------------------------
-- Warbound / account-bound detection
----------------------------------------------------------------------
local scanTooltip = CreateFrame("GameTooltip", "LHScanTooltip", nil, "GameTooltipTemplate")
scanTooltip:SetOwner(WorldFrame, "ANCHOR_NONE")

local function IsWarbound(itemLink)
    if not itemLink then return false end

    scanTooltip:ClearLines()
    scanTooltip:SetHyperlink(itemLink)

    for i = 2, scanTooltip:NumLines() do
        local line = _G["LHScanTooltipTextLeft" .. i]
        if line then
            local text = line:GetText()
            if text then
                local lower = text:lower()
                if lower:find("warbound") or lower:find("account bound") or lower:find("accountbound") then
                    return true
                end
            end
        end
    end

    return false
end

----------------------------------------------------------------------
-- Dedup table
----------------------------------------------------------------------
local recentLoot = {}

----------------------------------------------------------------------
-- Chat message loot parsing (fires for ALL players' loot)
----------------------------------------------------------------------

--- Convert a Blizzard global string (with %s, %d, %1$s etc.) into
--- a Lua capture pattern.
local function GlobalStringToPattern(gstr)
    local pat = gstr:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
    pat = pat:gsub("%%%%(%d)%$s", "(.+)")
    pat = pat:gsub("%%%%(%d)%$d", "(%%d+)")
    pat = pat:gsub("%%%%s", "(.+)")
    pat = pat:gsub("%%%%d", "(%%d+)")
    return pat
end

local PATTERNS = {}

local function BuildPatterns()
    if LOOT_ITEM then
        PATTERNS[#PATTERNS + 1] = { pattern = GlobalStringToPattern(LOOT_ITEM), selfLoot = false }
    end
    if LOOT_ITEM_MULTIPLE then
        PATTERNS[#PATTERNS + 1] = { pattern = GlobalStringToPattern(LOOT_ITEM_MULTIPLE), selfLoot = false }
    end
    if LOOT_ITEM_SELF then
        PATTERNS[#PATTERNS + 1] = { pattern = GlobalStringToPattern(LOOT_ITEM_SELF), selfLoot = true }
    end
    if LOOT_ITEM_SELF_MULTIPLE then
        PATTERNS[#PATTERNS + 1] = { pattern = GlobalStringToPattern(LOOT_ITEM_SELF_MULTIPLE), selfLoot = true }
    end
    if LOOT_ITEM_PUSHED_SELF then
        PATTERNS[#PATTERNS + 1] = { pattern = GlobalStringToPattern(LOOT_ITEM_PUSHED_SELF), selfLoot = true }
    end
    if LOOT_ITEM_PUSHED_SELF_MULTIPLE then
        PATTERNS[#PATTERNS + 1] = { pattern = GlobalStringToPattern(LOOT_ITEM_PUSHED_SELF_MULTIPLE), selfLoot = true }
    end
    -- Hardcoded English fallbacks
    if #PATTERNS == 0 then
        PATTERNS[#PATTERNS + 1] = { pattern = "(.+) receives? loot: (.+)%.", selfLoot = false }
        PATTERNS[#PATTERNS + 1] = { pattern = "You receive loot: (.+)%.", selfLoot = true }
        PATTERNS[#PATTERNS + 1] = { pattern = "You receive item: (.+)%.", selfLoot = true }
    end
end

local function ParseLootMessage(msg)
    for _, p in ipairs(PATTERNS) do
        if p.selfLoot then
            local itemLink = msg:match(p.pattern)
            if itemLink then
                itemLink = itemLink:gsub("x%d+$", "")
                return itemLink, UnitName("player")
            end
        else
            local looter, itemLink = msg:match(p.pattern)
            if looter and itemLink then
                itemLink = itemLink:gsub("x%d+$", "")
                return itemLink, looter
            end
        end
    end
    return nil, nil
end

--- Process a loot item (shared by both CHAT_MSG_LOOT and ENCOUNTER_LOOT_RECEIVED)
local function ProcessItem(itemLink, playerName, className)
    if not itemLink or not playerName then return end

    local instanceName = GetCurrentInstanceName()
    if not instanceName then return end
	local instanceDifficulty = GetCurrentInstanceDifficulty()

    -- Clean realm suffix
    playerName = playerName:match("^(.-)%-") or playerName

    -- Dedup: use itemID + player + 5-second window
    -- This prevents double-recording from both events firing for the same drop,
    -- but allows different items to the same player in the same window.
    local itemID = itemLink:match("item:(%d+)") or itemLink
    local dedupKey = itemID .. ":" .. playerName .. ":" .. tostring(math.floor(time() / 5))
    if recentLoot[dedupKey] then return end

    -- Determine quality
    local quality = GetQualityFromLink(itemLink)

    if not quality then
        -- Item not cached yet; retry after 1s
        C_Timer.After(1, function()
            local _, _, q = C_Item.GetItemInfo(itemLink)
            if not q then q = GetQualityFromLink(itemLink) end
            EnsureDB()
            if q and q >= (LootHoardDB.settings.minQuality or EPIC_QUALITY) then
                if IsWarbound(itemLink) then return end

                if recentLoot[dedupKey] then return end
                recentLoot[dedupKey] = true
                C_Timer.After(10, function() recentLoot[dedupKey] = nil end)

                local itemName = C_Item.GetItemInfo(itemLink) or itemLink:match("%[(.-)%]") or "Unknown"
                local classToken = className or ResolveClass(playerName)
                RecordLoot(itemLink, itemName, q, playerName, classToken, instanceName, instanceDifficulty, lastBossName)
                ns.RefreshLootDisplay()
                print("|cff00ccff[LH]|r Tracked (delayed): " .. itemLink .. " -> " .. playerName)
            end
        end)
        return
    end

    -- Quality gate
    EnsureDB()
    if quality < (LootHoardDB.settings.minQuality or EPIC_QUALITY) then return end

    -- Skip warbound items
    if IsWarbound(itemLink) then return end

    -- Commit dedup
    recentLoot[dedupKey] = true
    C_Timer.After(10, function() recentLoot[dedupKey] = nil end)

    local itemName = C_Item.GetItemInfo(itemLink) or itemLink:match("%[(.-)%]") or "Unknown"
    local classToken = className or ResolveClass(playerName)
    RecordLoot(itemLink, itemName, q, playerName, classToken, instanceName, instanceDifficulty, lastBossName)

    print("|cff00ccff[LH]|r Tracked: " .. itemLink .. " -> " .. playerName)
    ns.RefreshLootDisplay()
end

----------------------------------------------------------------------
-- Chat filter hook (backup detection)
----------------------------------------------------------------------
local function LootChatFilter(chatFrame, event, msg, ...)
    if event == "CHAT_MSG_LOOT" then
        local itemLink, looterName = ParseLootMessage(msg)
        if itemLink and looterName then
            ProcessItem(itemLink, looterName, nil)
        end
    end
    return false
end

----------------------------------------------------------------------
-- Event handling
----------------------------------------------------------------------
local EventFrame = CreateFrame("Frame")
EventFrame:RegisterEvent("ADDON_LOADED")
EventFrame:RegisterEvent("ENCOUNTER_END")
EventFrame:RegisterEvent("BOSS_KILL")
EventFrame:RegisterEvent("ENCOUNTER_LOOT_RECEIVED")
EventFrame:RegisterEvent("CHAT_MSG_LOOT")

EventFrame:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" then
        local name = ...
        if name == addonName then
            EnsureDB()
            BuildPatterns()
            ChatFrame_AddMessageEventFilter("CHAT_MSG_LOOT", LootChatFilter)
            print("|cff00ccff[LootHoard]|r Loaded. Type |cff00ff00/lh|r to open. " ..
                  tostring(#LootHoardDB.loot) .. " items tracked.")
            self:UnregisterEvent("ADDON_LOADED")
        end

    elseif event == "BOSS_KILL" then
        local _, bossName = ...
        if bossName then lastBossName = bossName end

    elseif event == "ENCOUNTER_END" then
        local _, bossName, _, _, success = ...
        if success == 1 and bossName then lastBossName = bossName end

    elseif event == "ENCOUNTER_LOOT_RECEIVED" then
        local encounterID, itemID, itemLink, quantity, playerName, className = ...
        ProcessItem(itemLink, playerName, className)

    elseif event == "CHAT_MSG_LOOT" then
        local msg = ...
        local itemLink, looterName = ParseLootMessage(msg)
        if itemLink and looterName then
            ProcessItem(itemLink, looterName, nil)
        end
    end
end)

----------------------------------------------------------------------
-- Slash commands
----------------------------------------------------------------------
SLASH_LOOTHOARD1 = "/rlt"
SLASH_LOOTHOARD2 = "/loothoard"
SLASH_LOOTHOARD3 = "/lhoard"
SLASH_LOOTHOARD4 = "/lh"

SlashCmdList["LOOTHOARD"] = function(msg)
    msg = (msg or ""):lower():trim()

    if msg == "clear" then
        StaticPopup_Show("LH_CONFIRM_CLEAR")
    elseif msg == "export" then
        ns.ShowExportWindow()
    elseif msg == "minimap" then
        ns.ToggleMinimapButton()
    elseif msg == "count" then
        EnsureDB()
        print("|cff00ccff[LootHoard]|r Total items tracked: " .. #LootHoardDB.loot)
    elseif msg == "help" then
        print("|cff00ccff[LootHoard]|r Commands:")
        print("  /rlt          - Toggle loot window")
        print("  /rlt export   - Open CSV export")
        print("  /rlt clear    - Clear all data")
        print("  /rlt count    - Show total items tracked")
        print("  /rlt minimap  - Toggle minimap button")
    else
        -- Toggle the main frame
        CreateMainFrame()
        if MainFrame:IsShown() then
            MainFrame:Hide()
        else
            MainFrame:Show()
            ns.RefreshLootDisplay()
        end
    end
end

----------------------------------------------------------------------
-- Minimap button (simple LDB-style via LibDBIcon if available,
-- otherwise a basic minimap button)
----------------------------------------------------------------------
local function CreateMinimapButton()
    local btn = CreateFrame("Button", "LHMinimapButton", Minimap)
    btn:SetSize(32, 32)
    btn:SetFrameStrata("MEDIUM")
    btn:SetPoint("TOPLEFT", Minimap, "TOPLEFT", 2, -2)
    btn:SetMovable(true)
    btn:EnableMouse(true)
    btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    btn:RegisterForDrag("LeftButton")

    -- Icon
    local icon = btn:CreateTexture(nil, "ARTWORK")
    icon:SetSize(20, 20)
    icon:SetPoint("CENTER")
    icon:SetTexture("Interface\\Icons\\INV_Misc_Bag_10_Blue")

    -- Border
    local border = btn:CreateTexture(nil, "OVERLAY")
    border:SetSize(54, 54)
    border:SetPoint("CENTER")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

    -- Drag around minimap
    local minimapShapes = {
        ["ROUND"]           = { true,  true,  true,  true },
        ["SQUARE"]          = { false, false, false, false },
        ["CORNER-TOPLEFT"]  = { false, false, false, true  },
        ["CORNER-TOPRIGHT"] = { false, false, true,  false },
        ["CORNER-BOTTOMLEFT"]  = { false, true,  false, false },
        ["CORNER-BOTTOMRIGHT"] = { true,  false, false, false },
    }

    local isDragging = false
    btn:SetScript("OnDragStart", function(self)
        isDragging = true
        self:SetScript("OnUpdate", function(self)
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local scale = Minimap:GetEffectiveScale()
            cx, cy = cx / scale, cy / scale
            local angle = math.atan2(cy - my, cx - mx)
            local radius = 80
            self:ClearAllPoints()
            self:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
        end)
    end)
    btn:SetScript("OnDragStop", function(self)
        isDragging = false
        self:SetScript("OnUpdate", nil)
    end)

    btn:SetScript("OnClick", function(self, button)
        if button == "LeftButton" then
            SlashCmdList["LOOTHOARD"]("")
        elseif button == "RightButton" then
            SlashCmdList["LOOTHOARD"]("export")
        end
    end)

    btn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("LootHoard")
        GameTooltip:AddLine("|cffffffffLeft-click:|r Toggle window", 0.8, 0.8, 0.8)
        GameTooltip:AddLine("|cffffffffRight-click:|r Export data", 0.8, 0.8, 0.8)
        GameTooltip:Show()
    end)
    btn:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

-- Create minimap button when player enters world
local loadFrame = CreateFrame("Frame")
loadFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
loadFrame:SetScript("OnEvent", function(self)
    EnsureDB()
    CreateMinimapButton()
    if not LootHoardDB.settings.showMinimap then
        LHMinimapButton:Hide()
    end
    self:UnregisterEvent("PLAYER_ENTERING_WORLD")
end)

--- Toggle minimap button visibility and persist the setting.
function ns.ToggleMinimapButton()
    EnsureDB()
    LootHoardDB.settings.showMinimap = not LootHoardDB.settings.showMinimap
    if LootHoardDB.settings.showMinimap then
        if LHMinimapButton then LHMinimapButton:Show() end
        print("|cff00ccff[LootHoard]|r Minimap button |cff00ff00shown|r.")
    else
        if LHMinimapButton then LHMinimapButton:Hide() end
        print("|cff00ccff[LootHoard]|r Minimap button |cffff4444hidden|r.")
    end
end
