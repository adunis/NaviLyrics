-- NaviLyrics minimap button: left-click = show/hide player, right-click = settings,
-- shift-click = play/stop, drag = move it around the minimap.

local ADDON_NAME, ns = ...

local button

local function UpdatePosition()
  local angle = math.rad(ns.db.minimapAngle or 210)
  local radius = (Minimap:GetWidth() / 2) + 10
  button:ClearAllPoints()
  button:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

local function OnDragUpdate()
  local mx, my = Minimap:GetCenter()
  local px, py = GetCursorPosition()
  local scale = Minimap:GetEffectiveScale()
  px, py = px / scale, py / scale
  ns.db.minimapAngle = math.deg(math.atan2(py - my, px - mx))
  UpdatePosition()
end

function ns.UpdateMinimapButton()
  if button then button:SetShown(ns.db.minimapShown) end
end

function ns.CreateMinimapButton()
  button = CreateFrame("Button", "NaviLyricsMinimapButton", Minimap)
  button:SetSize(31, 31)
  button:SetFrameStrata("MEDIUM")
  button:SetFrameLevel(8)
  button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  button:RegisterForDrag("LeftButton")
  button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

  local bg = button:CreateTexture(nil, "BACKGROUND")
  bg:SetSize(20, 20)
  bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
  bg:SetPoint("TOPLEFT", 7, -5)

  local icon = button:CreateTexture(nil, "ARTWORK")
  icon:SetSize(18, 18)
  icon:SetPoint("TOPLEFT", 6, -6)
  if icon:SetTexture("Interface\\Icons\\INV_Misc_Drum_01") == false then
    icon:SetTexture("Interface\\Icons\\INV_Misc_QuestionMark")
  end
  icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)

  local border = button:CreateTexture(nil, "OVERLAY")
  border:SetSize(53, 53)
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  border:SetPoint("TOPLEFT")

  button:SetScript("OnClick", function(_, mouse)
    if mouse == "RightButton" then
      ns.OpenSettings()
    elseif IsShiftKeyDown() then
      ns.PlayOrStop()
    else
      ns.ToggleWindow()
    end
  end)
  button:SetScript("OnDragStart", function(self) self:SetScript("OnUpdate", OnDragUpdate) end)
  button:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)

  button:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("NaviLyrics")
    local t = ns.CurrentTrack()
    if t then
      GameTooltip:AddLine(t.title or "?", 1, 1, 1)
      GameTooltip:AddLine(t.artist or "", 0.7, 0.7, 0.7)
    else
      GameTooltip:AddLine("Not playing", 0.7, 0.7, 0.7)
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("Left-click: show / hide the player", 0.9, 0.9, 0.9)
    GameTooltip:AddLine("Shift-click: play / stop", 0.9, 0.9, 0.9)
    GameTooltip:AddLine("Right-click: settings", 0.9, 0.9, 0.9)
    GameTooltip:AddLine("Drag: move this button", 0.9, 0.9, 0.9)
    GameTooltip:Show()
  end)
  button:SetScript("OnLeave", function() GameTooltip:Hide() end)

  UpdatePosition()
  ns.UpdateMinimapButton()
end
