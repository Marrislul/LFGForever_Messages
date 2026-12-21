local APP = "LFGForever_Messages"
local TITLE = "LFG Forever Messages"

local Messages = LibStub("AceAddon-3.0"):NewAddon(APP, "AceConsole-3.0")
local AceConfig = LibStub("AceConfig-3.0")
local AceConfigDialog = LibStub("AceConfigDialog-3.0")
local AceDB = LibStub("AceDB-3.0")

-- How it works: LFG Forever reads its message from its saved settings at the moment you
-- click a button in the list. So right before the click (PreClick) the dungeon's own
-- message goes in there, and right after it (PostClick) the normal one comes back.
-- LFG Forever still fills in the placeholders and sends the whisper itself.

local MAX_BYTES = 255 -- one chat message

-- Group Finder categories
local DUNGEONS, RAIDS = 2, 114

-- The two whispers, by their names in LFG Forever's saved settings
local ASK, INVITE = "askToJoinMessage", "inviteMessage"

-- Saved per character, like LFG Forever's own messages: not every character has the key.
local defaults = {
    profile = {
        [ASK] = {},    -- activity ID -> message
        [INVITE] = {},
    },
}

local warned = false
local function WarnChanged()
    if warned then return end
    warned = true
    Messages:Print("LFG Forever works differently now, so your dungeon messages are not used. It sends its normal ones until this addon is updated.")
end

---------------------------------------------------------------------------
-- Which message
---------------------------------------------------------------------------

-- In boss fights the game hides Group Finder data from addons.
local function Readable(value)
    if value ~= nil and canaccessvalue(value) then return value end
end

-- The dungeons ticked in LFG Forever's window
local function TickedActivities()
    local content = LFGForeverFrame and LFGForeverFrame.Content
    local filter = content and content.FilterPanel
    if not filter or not filter.SelectedActivityIDs then return {} end
    return filter:SelectedActivityIDs() or {}
end

local function ListedActivities(resultID)
    local info = Readable(C_LFGList.GetSearchResultInfo(resultID))
    return info and Readable(info.activityIDs) or {}
end

-- The dungeons you invite for: your own listing, or without one the ticked ones
local function OwnActivities()
    local entry = C_LFGList.GetActiveEntryInfo()
    return entry and entry.activityIDs or TickedActivities()
end

-- The first dungeon that has its own message counts. Dungeons that are in both lists come
-- first; if there are none, all of the first list are looked at.
local function FindMessage(kind, activityIDs, preferredIDs)
    local texts = Messages.db.profile[kind]
    local anyShared = false
    for _, id in ipairs(activityIDs) do
        if tContains(preferredIDs, id) then
            if texts[id] then return texts[id] end
            anyShared = true
        end
    end
    if anyShared then return nil end
    for _, id in ipairs(activityIDs) do
        if texts[id] then return texts[id] end
    end
end

---------------------------------------------------------------------------
-- The swap around a click
---------------------------------------------------------------------------

local swapped -- { kind, normal message } while a dungeon's message is in place

local function Restore()
    if not swapped then return end
    LFGForeverCharDB[swapped.kind] = swapped.normal
    swapped = nil
end

local function Swap(kind, text)
    Restore()
    local normal = LFGForeverCharDB and LFGForeverCharDB[kind]
    -- LFG Forever always has a text here, an empty one if you deleted it.
    if type(normal) ~= "string" then return WarnChanged() end
    swapped = { kind = kind, normal = normal }
    LFGForeverCharDB[kind] = text:gsub("%%default%%", function() return normal end)
    C_Timer.After(0, Restore) -- in case PostClick doesn't come
end

local function BeforeAskToJoin(button)
    local group = ListedActivities(button:GetParent().resultID)
    local text = FindMessage(ASK, group, TickedActivities())
    if text then Swap(ASK, text) end
end

local function BeforeInvite(button)
    local player = ListedActivities(button:GetParent().resultID)
    local text = FindMessage(INVITE, OwnActivities(), player)
    if text then Swap(INVITE, text) end
end

---------------------------------------------------------------------------
-- LFG Forever's window
---------------------------------------------------------------------------

local hooked = {}

local function HookButton(button, beforeClick)
    if hooked[button] then return end
    hooked[button] = true
    button:HookScript("PreClick", beforeClick)
    button:HookScript("PostClick", Restore)
end

local function HookRow(row)
    if not row.resultID then return end -- a header
    if not row.LFGFAskToJoin or not row.LFGFInvite then return WarnChanged() end
    HookButton(row.LFGFAskToJoin, BeforeAskToJoin)
    HookButton(row.LFGFInvite, BeforeInvite)
end

-- In the header right of the portrait: free in the full window and in Compact mode, on
-- one line with LFG Forever's own controls there.
local function CreateMessagesButton(content)
    local button = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
    button:SetSize(90, 22)
    button:SetPoint("LEFT", content, "TOPLEFT", 64, -44)
    button:SetText("Messages")
    button.tooltipText = "Your own message for each dungeon"
    button:SetScript("OnClick", function()
        PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
        Messages:ToggleOptions()
    end)
end

function Messages:AttachToWindow(window)
    local content = window.Content
    if not content then return WarnChanged() end
    CreateMessagesButton(content)

    local list = content.ListPanel and content.ListPanel.ScrollBox
    if not list then return WarnChanged() end
    list:RegisterCallback(ScrollBoxListMixin.Event.OnInitializedFrame, function(_, row) HookRow(row) end, self)
    list:ForEachFrame(HookRow)
end

---------------------------------------------------------------------------
-- Options
---------------------------------------------------------------------------

-- All dungeons and raids the Group Finder offers: dungeons first, then by level
local function OfferedActivities()
    local list = {}
    for _, category in ipairs({ DUNGEONS, RAIDS }) do
        for _, id in ipairs(C_LFGList.GetAvailableActivities(category)) do
            local info = C_LFGList.GetActivityInfoTable(id)
            if info then
                local name = info.shortName ~= "" and info.shortName or info.fullName
                local label = category == RAIDS and name .. " (" .. RAID .. ")" or name
                list[#list + 1] = { id = id, name = label, dungeon = name, category = category, level = info.minLevelSuggestion or 0 }
            end
        end
    end
    table.sort(list, function(a, b)
        if a.category ~= b.category then return a.category < b.category end
        if a.level ~= b.level then return a.level < b.level end
        if a.name ~= b.name then return a.name < b.name end
        return a.id < b.id
    end)
    return list
end

-- About how long the whisper gets once %default% and the dungeon's name are filled in. A group
-- for several dungeons can still make it longer.
local function FilledLength(kind, text, dungeon)
    local normal = LFGForeverCharDB and LFGForeverCharDB[kind] or ""
    text = text:gsub("%%default%%", function() return normal end)
    text = text:gsub("%%dungeon%%", function() return dungeon end)
    text = text:gsub("%%dungeon_en%%", function() return dungeon end)
    return #text
end

local function MessageOption(kind, activity, order, name, desc)
    local id = activity.id
    return {
        type = "input",
        order = order,
        width = "full",
        name = name,
        desc = desc .. " Leave it empty to send LFG Forever's normal message.",
        get = function() return Messages.db.profile[kind][id] end,
        set = function(_, text)
            text = strtrim(text)
            Messages.db.profile[kind][id] = text ~= "" and text or nil
        end,
        validate = function(_, text)
            local length = FilledLength(kind, strtrim(text), activity.dungeon)
            if length > MAX_BYTES then
                return "That is too long. With everything filled in it has about " .. length
                    .. " characters, a chat message can only have " .. MAX_BYTES .. "."
            end
            return true
        end,
    }
end

local function NormalMessage(kind, order)
    local text = LFGForeverCharDB and LFGForeverCharDB[kind] or ""
    return { type = "description", order = order, name = "|cff999999Normal: " .. text .. "|r\n" }
end

local function DungeonOptions(activity, order)
    local profile = Messages.db.profile
    local hasOwn = profile[ASK][activity.id] or profile[INVITE][activity.id]
    return {
        type = "group",
        order = order,
        name = hasOwn and "|cff40ff40" .. activity.name .. "|r" or activity.name,
        args = {
            ask = MessageOption(ASK, activity, 1, "Ask to Join", "Sent to the group leader when you click Ask to Join."),
            askNormal = NormalMessage(ASK, 2),
            invite = MessageOption(INVITE, activity, 3, "Invite", "Sent to the player you invite with the + button."),
            inviteNormal = NormalMessage(INVITE, 4),
            help = {
                type = "description",
                order = 5,
                name = "|cffffd100%default%|r is the normal message, so \"%default%. Got no key\" just adds to it.\n\n"
                    .. "LFG Forever's placeholders work too: |cffffd100%dungeon% %dungeon_en%|r in both messages, "
                    .. "|cffffd100%class% %level% %talents% %role%|r only in Ask to Join.",
            },
        },
    }
end

-- Built anew every time the options are drawn: the Group Finder's list isn't there yet
-- at login, and dungeons that have their own message are green.
local function Options()
    local options = {
        type = "group",
        name = TITLE,
        childGroups = "tree",
        args = {
            intro = {
                type = "description",
                order = 0,
                name = "Pick a dungeon and write your own message for it, then press Enter. Dungeons that have one are green.\n",
            },
        },
    }
    for order, activity in ipairs(OfferedActivities()) do
        options.args["activity" .. activity.id] = DungeonOptions(activity, order)
    end
    return options
end

-- Opens on the dungeon that is ticked in LFG Forever
function Messages:OpenOptions()
    local ticked = TickedActivities()[1]
    if ticked then AceConfigDialog:SelectGroup(APP, "activity" .. ticked) end
    AceConfigDialog:Open(APP)
end

function Messages:ToggleOptions()
    if AceConfigDialog.OpenFrames[APP] then
        AceConfigDialog:Close(APP)
    else
        self:OpenOptions()
    end
end

---------------------------------------------------------------------------
-- Startup
---------------------------------------------------------------------------

function Messages:OnInitialize()
    self.db = AceDB:New("LFGForever_MessagesDB", defaults, true)
    AceConfig:RegisterOptionsTable(APP, Options)
    AceConfigDialog:SetDefaultSize(APP, 720, 480)
    AceConfigDialog:AddToBlizOptions(APP, TITLE)
    self:RegisterChatCommand("lfgm", "OpenOptions")
end

-- LFG Forever builds its window when you first open it and tells nobody, so look for it
-- until it is there.
function Messages:OnEnable()
    C_Timer.NewTicker(0.2, function(ticker)
        if not LFGForeverFrame then return end
        ticker:Cancel()
        self:AttachToWindow(LFGForeverFrame)
    end)
end
