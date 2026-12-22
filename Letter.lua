local _, ns = ...
local L = ns.L

-- Wanderer's mailbox, the letter chosen, read in place as a card: who wrote it (his round picture, who he is to you,
-- when it came), when it leaves (a chip), its subject, its words (they scroll), the auction house's account (a
-- sale: a receipt), what it holds as big tiles (a click takes one, Shift links it, Ctrl tries it on), and what can
-- be done with it: one main action (take it; to pay on delivery: asked first, the amount said), and quietly answer
-- it, send it back, delete it, report it (in the game's window, where its button is), keep a copy, open its item's
-- sheet. Nothing taken, paid, sent back or deleted without a click.

local W = Wanderer
local U = W and W.Util
local Skin = W and W.Skin
local Safe, Clean = U and U.Safe, U and U.Clean

-- (a modified click on an item, the game's way: Wanderer's from its API 22, else the agreed fallback)
local ItemClick = U.ItemClick

local PAD = 14 -- the card's inner margin
local ICON, TILE, TILE_GAP = 40, 48, 8 -- what the letter holds: the icon, a tile's height, the gap between tiles
local MAIN, SECOND = 40, 30 -- the main button's height, the quiet ones'
local COIN = "Interface\\Icons\\INV_Misc_Coin_01"
local LINES = 6 -- the auction house's account, its lines at most
local LINE = 22 -- (a summary line and its gap)
local DAYS_KEPT, DAYS_KEPT_COD = 30, 3 -- how long a letter stays: how long ago it came is told from it

local pane
local chosen -- the letter read: { index, sender, subject, body, invoice, takeable }
local paying -- a letter paid on delivery: the rest taken once the game has said so ({ index, sender, subject, at })

local function Me() return Clean(Safe(UnitName, "player")) end

-- The letter chosen ----------------------------------------------------------------------------------------------

-- The auction house's account of a letter: { kind, item, who, bid, deposit, cut, count, eta } (nil: none).
local function Invoice(index)
	local kind, item, who, bid, _, deposit, cut, _, etaHour, etaMin, count = Safe(rawget(_G, "GetInboxInvoiceInfo"), index)
	kind = Clean(kind)
	if not kind then return nil end
	return { kind = kind, item = Clean(item), who = Clean(who), bid = tonumber(Clean(bid)) or 0, deposit = tonumber(Clean(deposit)) or 0,
		cut = tonumber(Clean(cut)) or 0, count = tonumber(Clean(count)), etaHour = tonumber(Clean(etaHour)), etaMin = tonumber(Clean(etaMin)) }
end

-- A letter read: its words asked for (the game marks it read then), kept while it is chosen.
function ns.ChooseLetter(index)
	local _, _, sender, subject = Safe(GetInboxHeaderInfo, index)
	local body, _, _, takeable, isInvoice = Safe(rawget(_G, "GetInboxText"), index)
	body = Clean(body)
	chosen = { index = index, sender = Clean(sender), subject = Clean(subject), takeable = Clean(takeable) and true or false,
		body = type(body) == "string" and body:gsub("%$[Bb]", "\n") or "" }
	if Clean(isInvoice) then chosen.invoice = Invoice(index) end
	if pane then
		pane.offset = 0
		pane.note:SetText("")
	end
	ns.DrawSoon()
end

-- The letter chosen still there: found again when the letters before it went (its sender and subject), else let go.
function ns.ResolveChosen()
	if not chosen then return end
	if ns.SameLetter(chosen.index, chosen.sender, chosen.subject) then return end
	for index = 1, (ns.Letters()) do
		if ns.SameLetter(index, chosen.sender, chosen.subject) then
			chosen.index = index
			return
		end
	end
	chosen = nil
end

function ns.ChosenIndex() return chosen and chosen.index or nil end

-- A new visit: nothing chosen yet (nothing read without a click); the visit over: nothing left waiting.
function ns.LetterOpened() chosen, paying = nil, nil end
function ns.LetterClosed() chosen, paying = nil, nil end

-- Actions ------------------------------------------------------------------------------------------------------------

local function Note(text, role)
	if not pane then return end
	pane.note:SetText(text and Skin.Colorize(text, role or "warn") or "")
	ns.DrawSoon()
end

-- To pay on delivery: asked first, the amount said; paid by taking its first item (the game's way), the rest then
-- taken once the game has said so. slot: the item clicked (else the first).
local function AskPay(letter, slot)
	if ns.Running() then return end
	if letter.cod > (Clean(Safe(GetMoney)) or 0) then return Note(L.COD_SHORT:format(U.Coins(letter.cod)), "bad") end
	local first = slot or (letter.items[1] and letter.items[1].slot)
	if not first then return end
	local index = letter.index
	local sender, subject, money, cod, held = ns.LetterStamp(index)
	Skin.Ask(L.ASK_PAY:format(U.Coins(letter.cod), sender or "?"), function()
		if not ns.WindowInUse() or ns.Running() or not ns.SameLetter(index, sender, subject, money, cod, held) then return end
		paying = { index = index, sender = sender, subject = subject, at = GetTime() }
		Safe(TakeInboxItem, index, first)
	end)
end
ns.AskPay = AskPay -- (tests)

-- Deleted for good: only when the game allows it (never a player's letter: that one goes back); asked first while
-- it still holds gold or items.
local function Delete(letter)
	if ns.Running() or not letter.canDelete then return end
	local index = letter.index
	local sender, subject, money, cod, held = ns.LetterStamp(index)
	local function Now()
		-- (a take started meanwhile moves the letters under the index: nothing deleted then)
		if ns.Running() or not ns.SameLetter(index, sender, subject, money, cod, held) or not Clean(Safe(InboxItemCanDelete, index)) then return end
		Safe(rawget(_G, "DeleteInboxItem"), index)
		chosen = nil
		ns.DrawSoon()
	end
	if letter.money > 0 or letter.items[1] then
		return Skin.Ask(L.ASK_DELETE_FULL:format(letter.title), function() if ns.WindowInUse() then Now() end end)
	end
	Now()
end

-- Reported where the game has its button: its own window, this letter's place said.
local function Report(letter)
	local per = rawget(_G, "INBOXITEMS_TO_DISPLAY") or 7
	W.Print(L.REPORT_HOW:format(letter.sender or "?", math.floor((letter.index - 1) / per) + 1))
	ns.UseGame()
end

local function Primary()
	local letter = pane and pane.letter
	if not letter then return end
	local running = ns.Running()
	if running == "letter" then return ns.TakeLetter(letter.index) end
	if running then return end
	if letter.cod > 0 then return AskPay(letter) end
	ns.TakeLetter(letter.index)
end

-- The pane --------------------------------------------------------------------------------------------------------

-- What an item is by its name alone (its link, quality, icon, what a merchant gives): only when the game knows it.
local function ItemByName(name)
	if not name then return nil end
	local _, link, quality, _, _, _, _, _, _, icon, price = Safe(C_Item and C_Item.GetItemInfo or GetItemInfo, name)
	link = Clean(link)
	if not link then return nil end
	return { link = link, quality = tonumber(Clean(quality)), icon = Clean(icon), price = tonumber(Clean(price)) or 0 }
end

-- A tile of what the letter holds: an item (or its gold), big, its name in its quality's colour, how many you have;
-- its tooltip; a click takes it.
local function Square(parent)
	local square = CreateFrame("Button", nil, parent)
	square:SetHeight(TILE)
	square:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	square.card = Skin.Panel(square)
	square.card:SetAllPoints()
	square.icon = Skin.Icon(square, ICON)
	square.icon:SetPoint("LEFT", square, "LEFT", 5, 0)
	-- (on the icon: the kit's icon is a frame of its own, above what the square draws)
	local game = Skin.GameWindows()
	-- (the game look: the count in the game's number font, its square's light under the mouse, as its item buttons)
	square.count = game and square.icon:CreateFontString(nil, "OVERLAY", "NumberFontNormal") or Skin.Text(square.icon, "GameTooltipTextSmall", "text")
	square.count:SetPoint("BOTTOMRIGHT", square.icon, "BOTTOMRIGHT", -3, 3)
	square.name = Skin.Text(square, "GameTooltipText", "text")
	square.name:SetPoint("TOPLEFT", square.icon, "TOPRIGHT", 10, -4)
	square.name:SetPoint("RIGHT", square, "RIGHT", -8, 0)
	square.name:SetJustifyH("LEFT")
	if square.name.SetWordWrap then square.name:SetWordWrap(false) end
	square.have = Skin.Text(square, "GameTooltipTextSmall", "muted")
	square.have:SetPoint("BOTTOMLEFT", square.icon, "BOTTOMRIGHT", 10, 4)
	square.have:SetJustifyH("LEFT")
	local hover = square.icon:CreateTexture(nil, "OVERLAY")
	hover:SetAllPoints()
	if game then
		hover:SetTexture("Interface\\Buttons\\ButtonHilight-Square")
		hover:SetBlendMode("ADD")
	else
		hover:SetColorTexture(1, 1, 1, Skin.HOVER)
	end
	hover:Hide()
	square.hover = hover
	square:SetScript("OnEnter", function(self)
		self.hover:Show()
		local letter = pane.letter
		if not letter then return end
		local extra = {}
		if self.money then
			extra[1] = { L.TIP_GOLD:format(U.Coins(self.money)), Skin.RGB("good") }
		elseif self.item and letter.cod > 0 then
			extra[1] = { L.TIP_COD:format(U.Coins(letter.cod)), Skin.RGB("bad") }
		end
		extra[#extra + 1] = { letter.cod > 0 and L.SQUARE_PAY or L.SQUARE_TAKE, Skin.RGB("muted") }
		if self.item and not self.money and Skin.ShowGameTip then
			-- (the game's own tooltip of a letter's item, its count with it; else its link)
			Skin.ShowGameTip(self, function(tip)
				if tip.SetInboxItem then
					Safe(tip.SetInboxItem, tip, letter.index, self.item.slot)
				elseif self.item.link then
					tip:SetHyperlink(self.item.link)
				end
			end, "ANCHOR_RIGHT", extra)
		else
			Skin.ShowTip(self, extra, "ANCHOR_RIGHT")
		end
	end)
	square:SetScript("OnLeave", function(self)
		self.hover:Hide()
		Skin.HideTip(self)
	end)
	square:SetScript("OnClick", function(self)
		local letter = pane.letter
		if not letter then return end
		if self.item and ItemClick(self.item.link) then return end
		if ns.Running() then return end
		Skin.Play("click")
		if self.money then
			-- (a stranger's gold asked first)
			local index = letter.index
			local sender, subject, money, cod, held = ns.LetterStamp(index)
			return ns.ByHand(index, function() if ns.SameLetter(index, sender, subject, money, cod, held) then Safe(TakeInboxMoney, index) end end)
		end
		if not self.item then return end
		if letter.cod > 0 then return AskPay(letter, self.item.slot) end
		Safe(TakeInboxItem, letter.index, self.item.slot)
	end)
	return square
end

-- The link of the item a letter is about (the sheet of Wanderer Auction opens on it): the item it holds, else the one
-- of the auction house's account when the game knows it by name.
local function SheetLink(letter, invoice)
	local first = letter.items[1]
	if first and first.link then return first.link end
	local known = invoice and ItemByName(invoice.item)
	return known and known.link or nil
end

-- Wanderer Auction, there and switched on (its item sheet opens), else nil.
local function Auction()
	local auction = rawget(_G, "WandererAuction")
	if type(auction) ~= "table" or type(auction.ShowItemSheet) ~= "function" then return nil end
	return (type(auction.IsOn) ~= "function" or auction.IsOn()) and auction or nil
end

function ns.BuildLetter(frame)
	pane = frame
	pane.squares = {}
	-- The letter is a card.
	pane.card = Skin.Panel(pane)
	pane.card:SetAllPoints()
	-- Nothing chosen: a calm line (and the way to write, when the box is empty).
	pane.invite = Skin.Text(pane, "GameTooltipText", "muted")
	pane.invite:SetPoint("CENTER", pane, "CENTER", 0, 20)
	pane.invite:SetJustifyH("CENTER")
	pane.write = Skin.SmallButton(pane, Skin.GlyphText("pencil", "label") .. " " .. L.WRITE_ONE, function() ns.ShowTab("write") end,
		L.WRITE_ONE_DESC, 24)
	pane.write:SetPoint("TOP", pane.invite, "BOTTOM", 0, -14)
	-- Who, when (and when it leaves, in a chip), what about.
	pane.avatar = ns.Avatar(pane, 46)
	pane.avatar:SetPoint("TOPLEFT", pane, "TOPLEFT", PAD, -PAD)
	pane.pill = Skin.Chip(pane)
	pane.pill:SetPoint("TOPRIGHT", pane, "TOPRIGHT", -PAD, -(PAD + 2))
	pane.sender = Skin.Text(pane, "GameTooltipHeaderText", "gold")
	pane.sender:SetJustifyH("LEFT")
	if pane.sender.SetWordWrap then pane.sender:SetWordWrap(false) end
	pane.meta = Skin.Text(pane, "GameTooltipTextSmall", "muted")
	pane.meta:SetPoint("TOPLEFT", pane.sender, "BOTTOMLEFT", 0, -4)
	pane.meta:SetPoint("RIGHT", pane, "RIGHT", -PAD, 0)
	pane.meta:SetJustifyH("LEFT")
	pane.subject = Skin.Text(pane, "GameFontHighlightLarge", "text")
	pane.subject:SetPoint("TOPLEFT", pane, "TOPLEFT", PAD, -(PAD + 46 + 12))
	pane.subject:SetJustifyH("LEFT")
	if pane.subject.SetMaxLines then pane.subject:SetMaxLines(2) end
	pane.rule = Skin.Rule(pane)
	-- Its words, the auction house's receipt above them, and what it holds under them: they scroll.
	pane.scroll = CreateFrame("ScrollFrame", nil, pane)
	pane.scroll:EnableMouseWheel(true)
	pane.child = CreateFrame("Frame", nil, pane.scroll)
	pane.child:SetSize(10, 10)
	pane.scroll:SetScrollChild(pane.child)
	-- (a sale's receipt: what you receive, big; the item and who bought it; the account in lines)
	pane.receipt = Skin.Panel(pane.child)
	pane.receipt.edges.Color(Skin.RGB("gold", 0.5))
	pane.receipt.caps = Skin.Caps(pane.receipt, L.INV_RECEIVE)
	pane.receipt.caps:SetPoint("TOP", pane.receipt, "TOP", 0, -12)
	pane.receipt.amount = Skin.Text(pane.receipt, "GameFontNormalHuge", "gold")
	pane.receipt.amount:SetPoint("TOP", pane.receipt.caps, "BOTTOM", 0, -4)
	pane.receipt.better = Skin.Text(pane.receipt, "GameTooltipTextSmall", "good")
	pane.receipt.better:SetPoint("TOP", pane.receipt.amount, "BOTTOM", 0, -3)
	pane.sale = CreateFrame("Frame", nil, pane.child)
	pane.sale.card = Skin.Panel(pane.sale)
	pane.sale.card:SetAllPoints()
	pane.sale.icon = Skin.Icon(pane.sale, ICON)
	pane.sale.icon:SetPoint("LEFT", pane.sale, "LEFT", 5, 0)
	pane.sale.count = Skin.Text(pane.sale.icon, "GameTooltipTextSmall", "text")
	pane.sale.count:SetPoint("BOTTOMRIGHT", pane.sale.icon, "BOTTOMRIGHT", -3, 3)
	pane.sale.name = Skin.Text(pane.sale, "GameTooltipText", "text")
	pane.sale.name:SetPoint("TOPLEFT", pane.sale.icon, "TOPRIGHT", 10, -4)
	pane.sale.name:SetPoint("RIGHT", pane.sale, "RIGHT", -8, 0)
	pane.sale.name:SetJustifyH("LEFT")
	pane.sale.who = Skin.Text(pane.sale, "GameTooltipTextSmall", "muted")
	pane.sale.who:SetPoint("BOTTOMLEFT", pane.sale.icon, "BOTTOMRIGHT", 10, 4)
	pane.sale.who:SetPoint("RIGHT", pane.sale, "RIGHT", -8, 0)
	pane.sale.who:SetJustifyH("LEFT")
	pane.lines = {}
	local anchor
	for index = 1, LINES do
		local line = Skin.SummaryLine(pane.child, anchor, "", false)
		if not anchor then
			line:ClearAllPoints()
			line:SetPoint("TOPLEFT", pane.child, "TOPLEFT", 0, 0)
			line:SetPoint("RIGHT", pane.child, "RIGHT", -8, 0)
		end
		line.label:SetTextColor(Skin.RGB("label"))
		pane.lines[index] = line
		anchor = line
	end
	pane.body = Skin.Text(pane.child, "GameTooltipText", "soft")
	pane.body:SetJustifyH("LEFT")
	if pane.body.SetSpacing then pane.body:SetSpacing(3) end
	pane.offset = 0
	local function Scroll(offset)
		local most = math.max(0, (pane.childHeight or 0) - (pane.viewHeight or 0))
		pane.offset = math.max(0, math.min(most, math.floor(offset + 0.5)))
		pane.scroll:SetVerticalScroll(pane.offset)
		pane.bar:Set(pane.childHeight or 0, pane.viewHeight or 0, pane.offset)
	end
	pane.bar = Skin.ScrollBar(pane, Scroll)
	pane.bar:SetPoint("TOPRIGHT", pane.scroll, "TOPRIGHT", 0, 0)
	pane.bar:SetPoint("BOTTOMRIGHT", pane.scroll, "BOTTOMRIGHT", 0, 0)
	pane.scroll:SetScript("OnMouseWheel", function(_, delta) Scroll(pane.offset - delta * 40) end)
	-- (a controller reaches it: its right stick scrolls it then)
	pane.scroll:EnableMouse(true)
	pane.scroll.padTip = true
	-- What it holds.
	pane.holds = Skin.Caps(pane.child, L.IN_LETTER, "kicker")
	for index = 1, 1 + (ATTACHMENTS_MAX_RECEIVE or 16) do pane.squares[index] = Square(pane.child) end
	-- What can be done: one main action (gold), the others quiet beside it.
	pane.take = Skin.Button(pane, "", Primary, "main", 140)
	pane.take:SetHeight(MAIN)
	pane.take:SetPoint("BOTTOMLEFT", pane, "BOTTOMLEFT", PAD, PAD)
	Skin.Tooltip(pane.take, function()
		local letter = pane.letter
		if not letter then return nil end
		return letter.cod > 0 and L.PAY_DESC or L.TAKE_LETTER_DESC
	end, "ANCHOR_TOP")
	local function Act(fn) return function() if pane.letter then fn(pane.letter) end end end
	pane.actions = {
		{ key = "sheet", button = Skin.SmallButton(pane, L.ITEM_SHEET, Act(function(letter)
			local link = SheetLink(letter, chosen and chosen.invoice)
			local auction = Auction()
			if link and auction then auction.ShowItemSheet(link) end
		end), L.ITEM_SHEET_DESC, SECOND) },
		{ key = "reply", button = Skin.SmallButton(pane, Skin.GlyphText("pencil", "label") .. " " .. L.REPLY,
			Act(function(letter) ns.Reply(letter.sender, letter.subject) end), L.REPLY_DESC, SECOND) },
		{ key = "back", button = Skin.SmallButton(pane, Skin.GlyphText("undo", "label") .. " " .. L.LETTER_RETURN,
			Act(function(letter) if not ns.Running() then ns.AskReturn(letter.index) end end), L.RETURN_DESC, SECOND) },
		{ key = "delete", button = Skin.SmallButton(pane, Skin.GlyphText("close", "label") .. " " .. L.DELETE, Act(Delete), L.DELETE_DESC, SECOND) },
		{ key = "copy", button = Skin.SmallButton(pane, Skin.GlyphText("plus", "label") .. " " .. L.COPY,
			Act(function(letter) Safe(rawget(_G, "TakeInboxTextItem"), letter.index) end), L.COPY_DESC, SECOND) },
		{ key = "report", button = Skin.SmallButton(pane, Skin.GlyphText("bell", "label") .. " " .. L.REPORT, Act(Report), L.REPORT_DESC, SECOND) },
	}
	pane.note = Skin.Text(pane, "GameTooltipTextSmall", "warn")
	pane.note:SetJustifyH("LEFT")
	function pane:Fit() ns.DrawLetter() end
end

-- What the auction house's account says, line by line: { label, value } (a sale's receipt has its own: ReceiptLines).
local function InvoiceLines(invoice)
	local item = invoice.item or "?"
	if invoice.count and invoice.count > 1 then item = item .. " x" .. invoice.count end
	local who = invoice.who or L.INV_MANY
	if invoice.kind == "buyer" then
		return { { L.INV_BOUGHT, item }, { L.INV_SELLER, who }, { L.INV_PAID, U.Coins(invoice.bid) } }
	end
	local get = invoice.bid + invoice.deposit - invoice.cut
	if invoice.kind == "seller_temp_invoice" then
		local lines = { { L.INV_SOLD, item }, { L.INV_BUYER, who }, { L.INV_PENDING, Skin.Colorize(U.Coins(get), "good") } }
		if invoice.etaHour then
			local at = rawget(_G, "GameTime_GetFormattedTime")
			local time = at and Clean(Safe(at, invoice.etaHour, invoice.etaMin or 0, true)) or ("%02d:%02d"):format(invoice.etaHour, invoice.etaMin or 0)
			lines[#lines + 1] = { L.INV_ARRIVES, time }
		end
		return lines
	end
	return { { L.INV_SOLD, item }, { L.INV_BUYER, who }, { L.INV_PRICE, U.Coins(invoice.bid) },
		{ L.INV_DEPOSIT, U.Coins(invoice.deposit) }, { L.INV_CUT, Skin.Colorize(U.Coins(-invoice.cut), "bad") },
		{ L.INV_RECEIVE, Skin.Colorize(U.Coins(get), "good") } }
end

-- The detail of a sale, under its receipt: the price, the deposit given back, the house's share, what is for you.
local function ReceiptLines(invoice)
	local get = invoice.bid + invoice.deposit - invoice.cut
	return { { L.INV_PRICE, U.Coins(invoice.bid) }, { L.INV_DEPOSIT, "+ " .. U.Coins(invoice.deposit) },
		{ L.INV_CUT, Skin.Colorize("- " .. U.Coins(invoice.cut), "bad") }, { L.INV_RECEIVE, Skin.Colorize(U.Coins(get), "gold") } }
end

-- Who, when: how long ago it came (about: told from the days it has left), and what it is to you.
local function Meta(letter)
	local parts = {}
	local relation = ns.RelationOf and ns.RelationOf(letter)
	if relation then parts[#parts + 1] = relation end
	if letter.days then
		local kept = letter.cod > 0 and DAYS_KEPT_COD or DAYS_KEPT
		local ago = kept - letter.days
		if ago >= 0 and letter.days <= kept then
			parts[#parts + 1] = ago < 1 / 24 and L.ARRIVED_NOW or L.ARRIVED:format(U.Ago(math.floor(ago * 86400)))
		end
	end
	if letter.returned then parts[#parts + 1] = L.RETURNED end
	return table.concat(parts, U.SEPARATOR)
end

-- The letter's end in a chip: back to its sender, or destroyed, in so many days (the warning colour when soon).
local function DrawPill(letter)
	if not letter.days then return pane.pill:Set(nil) end
	local words = letter.canDelete and L.PILL_GONE or L.PILL_BACK
	pane.pill:Set(words:format(U.Ago(math.floor(letter.days * 86400))), "grey")
	if letter.days <= ns.SOON_DAYS then
		pane.pill.text:SetTextColor(Skin.RGB("warn"))
		pane.pill.ground:SetColorTexture(Skin.RGB("warn", 0.14))
	end
end

-- known: the letter as the inbox just read it (else read again here).
function ns.DrawLetter(known)
	if not pane then return end
	local width, height = pane:GetWidth() or 0, pane:GetHeight() or 0
	local inner = math.max(60, width - PAD * 2)
	local index = chosen and chosen.index
	local letter = index and (known and known.index == index and known or ns.ReadLetter(index))
	pane.letter = letter
	local reading = letter ~= nil
	for _, piece in ipairs({ pane.avatar, pane.sender, pane.meta, pane.subject, pane.rule, pane.scroll, pane.bar, pane.take, pane.note }) do
		piece:SetShown(reading)
	end
	for _, action in ipairs(pane.actions) do action.button:SetShown(false) end
	for _, square in ipairs(pane.squares) do square:Hide() end
	pane.receipt:Hide()
	pane.sale:Hide()
	local empty = (ns.Letters()) == 0
	pane.invite:SetShown(not reading)
	pane.write:SetShown(not reading and empty)
	if not reading then
		pane.pill:Set(nil)
		pane.invite:SetText(empty and L.LETTER_NONE or L.LETTER_CHOOSE)
		pane.invite:SetWidth(math.max(100, width - 40))
		return
	end
	-- Who, when, what about.
	pane.avatar:Set(letter)
	DrawPill(letter)
	pane.sender:ClearAllPoints()
	pane.sender:SetPoint("TOPLEFT", pane.avatar, "TOPRIGHT", 10, -2)
	if pane.pill:IsShown() then pane.sender:SetPoint("TOPRIGHT", pane.pill, "TOPLEFT", -8, 0) else pane.sender:SetPoint("TOPRIGHT", pane, "TOPRIGHT", -PAD, -(PAD + 2)) end
	pane.sender:SetText(letter.sender or letter.title)
	pane.meta:SetText(Meta(letter))
	pane.subject:SetWidth(inner)
	pane.subject:SetText(letter.subject)
	local subjectHeight = letter.subject ~= "" and U.Measure(pane.subject, "GetStringHeight", 18) or 0
	local head = PAD + 46 + 12 + subjectHeight + 10
	pane.rule:ClearAllPoints()
	pane.rule:SetPoint("TOPLEFT", pane, "TOPLEFT", PAD, -(head - 5))
	pane.rule:SetPoint("RIGHT", pane, "RIGHT", -PAD, 0)
	-- What can be done, from the bottom: the main button and the quiet ones (on a row above it when they do not fit).
	local running = ns.Running()
	local holds = letter.money > 0 or letter.items[1] ~= nil
	pane.take:SetShown(holds or running == "letter")
	if running == "letter" then
		pane.take:SetText(L.MAIL_STOP_COUNT:format(ns.Progress()))
	elseif letter.cod > 0 then
		pane.take:SetText(L.PAY_AND_TAKE:format(U.Coins(letter.cod)))
	elseif letter.money > 0 and not letter.items[1] then
		pane.take:SetText(L.TAKE_MONEY:format(U.Coins(letter.money)))
	else
		pane.take:SetText(L.TAKE_THIS)
	end
	pane.take:Fit()
	pane.take:SetEnabled(not running or running == "letter")
	local me = Me()
	local shown = {
		sheet = Auction() ~= nil and chosen.invoice ~= nil and SheetLink(letter, chosen.invoice) ~= nil,
		reply = letter.canReply and letter.sender ~= nil and letter.sender ~= me,
		back = ns.CanReturn(letter.index) and true or false,
		delete = letter.canDelete,
		copy = rawget(_G, "TakeInboxTextItem") ~= nil and chosen.takeable and not letter.textCreated,
		report = rawget(_G, "CanComplainInboxItem") ~= nil and Clean(Safe(rawget(_G, "CanComplainInboxItem"), letter.index)) and true or false,
	}
	local actionsWidth, visible = 0, {}
	for _, action in ipairs(pane.actions) do
		if shown[action.key] then
			visible[#visible + 1] = action.button
			action.button:SetEnabled(not running)
			actionsWidth = actionsWidth + action.button:GetWidth() + 6
		end
	end
	local takeWidth = pane.take:IsShown() and pane.take:GetWidth() + 12 or 0
	local raised = takeWidth + actionsWidth > inner
	local y = raised and (PAD + MAIN + 6) or (PAD + (MAIN - SECOND) / 2)
	local previous
	for count = #visible, 1, -1 do
		local button = visible[count]
		button:ClearAllPoints()
		if previous then button:SetPoint("RIGHT", previous, "LEFT", -6, 0) else button:SetPoint("BOTTOMRIGHT", pane, "BOTTOMRIGHT", -PAD, y) end
		button:Show()
		previous = button
	end
	local bottom = PAD + (raised and (MAIN + 6 + SECOND) or MAIN) + 10
	-- A word on what was asked (not enough gold to pay): over the buttons.
	pane.note:ClearAllPoints()
	pane.note:SetPoint("BOTTOMLEFT", pane, "BOTTOMLEFT", PAD, bottom)
	pane.note:SetPoint("RIGHT", pane, "RIGHT", -PAD, 0)
	if (pane.note:GetText() or "") ~= "" then bottom = bottom + 18 end
	-- The scrolling part, in what is left: the receipt or the account, the words, what the letter holds.
	local viewHeight = math.max(40, height - head - bottom - 6)
	local childWidth = inner
	pane.scroll:ClearAllPoints()
	pane.scroll:SetPoint("TOPLEFT", pane, "TOPLEFT", PAD, -head)
	pane.scroll:SetSize(childWidth, viewHeight)
	pane.child:SetWidth(childWidth)
	local room = childWidth - 14
	local top = 0
	local invoice = chosen.invoice
	local lines
	if invoice and invoice.kind == "seller" then
		-- A sale: "You receive" big, what it is better than the merchant, the item and its buyer, then the account.
		local item = ItemByName(invoice.item)
		local get = invoice.bid + invoice.deposit - invoice.cut
		pane.receipt.amount:SetText(U.Coins(get))
		local better = item and item.price > 0 and invoice.count and (get - item.price * invoice.count) or nil
		pane.receipt.better:SetText(better and better > 0 and L.BETTER_VENDOR:format(U.Coins(better)) or "")
		local receiptHeight = 12 + U.Measure(pane.receipt.caps, "GetStringHeight", 12) + 4 + U.Measure(pane.receipt.amount, "GetStringHeight", 28)
			+ (better and better > 0 and (3 + U.Measure(pane.receipt.better, "GetStringHeight", 12)) or 0) + 12
		pane.receipt:ClearAllPoints()
		pane.receipt:SetPoint("TOPLEFT", pane.child, "TOPLEFT", 0, 0)
		pane.receipt:SetSize(room, receiptHeight)
		pane.receipt:Show()
		top = receiptHeight + 8
		pane.sale:ClearAllPoints()
		pane.sale:SetPoint("TOPLEFT", pane.child, "TOPLEFT", 0, -top)
		pane.sale:SetSize(room, TILE)
		pane.sale.icon:Set(item and item.icon or "Interface\\Icons\\INV_Misc_QuestionMark", item and item.quality)
		pane.sale.count:SetText(invoice.count and invoice.count > 1 and tostring(invoice.count) or "")
		pane.sale.name:SetText(invoice.item or "?")
		local r, g, b = U.QualityColor(item and item.quality or 1)
		pane.sale.name:SetTextColor(r, g, b)
		pane.sale.who:SetText(L.SALE_TO:format(invoice.who or L.INV_MANY))
		pane.sale:Show()
		top = top + TILE + 10
		lines = ReceiptLines(invoice)
	else
		lines = invoice and InvoiceLines(invoice) or {}
	end
	for number, line in ipairs(pane.lines) do
		local words = lines[number]
		line:SetShown(words ~= nil)
		if words then
			line.label:SetText(words[1])
			line.value:SetText(words[2])
		end
	end
	if pane.lines[1] then
		pane.lines[1]:ClearAllPoints()
		pane.lines[1]:SetPoint("TOPLEFT", pane.child, "TOPLEFT", 0, -top)
		pane.lines[1]:SetPoint("RIGHT", pane.child, "RIGHT", -8, 0)
	end
	if #lines > 0 then top = top + #lines * LINE + 12 end
	pane.body:ClearAllPoints()
	pane.body:SetPoint("TOPLEFT", pane.child, "TOPLEFT", 0, -top)
	pane.body:SetWidth(room)
	pane.body:SetText(chosen.body ~= "" and chosen.body or (#lines == 0 and Skin.Colorize(L.NO_WORDS, "muted") or ""))
	local textHeight = U.Measure(pane.body, "GetStringHeight", 14)
	top = top + textHeight + 12
	-- What it holds, big: its gold, then its items, two to a row (one when the pane is narrow).
	local squares = {}
	if letter.money > 0 and (letter.items[1] or letter.cod > 0) then squares[#squares + 1] = { money = letter.money } end
	for _, item in ipairs(letter.items) do squares[#squares + 1] = { item = item } end
	pane.holds:SetShown(squares[1] ~= nil)
	if squares[1] then
		pane.holds:ClearAllPoints()
		pane.holds:SetPoint("TOPLEFT", pane.child, "TOPLEFT", 0, -top)
		top = top + 20
		local columns = room >= 330 and 2 or 1
		local tileWidth = math.floor((room - (columns - 1) * TILE_GAP) / columns)
		for number, what in ipairs(squares) do
			local square = pane.squares[number]
			square.money, square.item = what.money, what.item
			if what.money then
				square.icon:Set(COIN, nil)
				square.count:SetText("")
				square.name:SetText(U.Coins(what.money))
				square.name:SetTextColor(Skin.RGB("gold"))
				square.have:SetText("")
			else
				local item = what.item
				square.icon:Set(item.icon, item.quality)
				square.count:SetText(item.count > 1 and tostring(item.count) or "")
				square.name:SetText(item.name)
				square.name:SetTextColor(U.QualityColor(item.quality or 1))
				square.have:SetText(item.id and L.HAVE_N:format(U.ItemCount(item.id)) or "")
			end
			local column, row = (number - 1) % columns, math.floor((number - 1) / columns)
			square:ClearAllPoints()
			square:SetPoint("TOPLEFT", pane.child, "TOPLEFT", column * (tileWidth + TILE_GAP), -(top + row * (TILE + TILE_GAP)))
			square:SetWidth(tileWidth)
			square:SetEnabled(not running)
			square:Show()
		end
		top = top + math.ceil(#squares / columns) * (TILE + TILE_GAP)
	end
	pane.childHeight = top + 4
	pane.viewHeight = viewHeight
	pane.child:SetHeight(pane.childHeight)
	local most = math.max(0, pane.childHeight - viewHeight)
	pane.offset = math.min(pane.offset or 0, most)
	pane.scroll:SetVerticalScroll(pane.offset)
	pane.bar:Set(pane.childHeight, viewHeight, pane.offset)
end

-- The game's answers: a letter paid on delivery, the rest of it taken (a click already said yes to it).
function ns.OnLetterEvent(event)
	if event ~= "MAIL_INBOX_UPDATE" or not paying then return end
	local wait = paying
	if GetTime() - wait.at > 10 or not ns.SameLetter(wait.index, wait.sender, wait.subject) then
		paying = nil
		return
	end
	local _, _, _, _, money, cod = Safe(GetInboxHeaderInfo, wait.index)
	if (Clean(cod) or 0) > 0 then return end
	paying = nil
	-- (what is left in it, if anything)
	local rest = (Clean(money) or 0) > 0
	for slot = 1, ATTACHMENTS_MAX_RECEIVE or 16 do rest = rest or Clean(Safe(GetInboxItem, wait.index, slot)) ~= nil end
	if rest and not ns.Running() then ns.TakeLetter(wait.index) end
end
