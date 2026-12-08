--[[
  tests/support/mock.lua
  Minimal, deliberately strict mock of the YGOPro Lua API.

  The mock is used to execute a card script's `initial_effect` outside the
  real game.  It is *not* a duel simulator: it only provides the object
  model and the registration API that scripts touch while loading.

  Design rules:
    * Every Set*/Get*/Is* method that the real core exposes must exist.
      A missing method therefore becomes a hard error, which is exactly how
      typos such as SetCounterLimit() are caught.
    * Argument checks mirror the core's Lua bindings (e.g. SetOperation(nil)
      raises `Parameter 2 should be "Function"`).
    * Card instances get a private metatable because utility.lua stores
      card_code_list / material metadata on getmetatable(card).

  Returned value:
    { install = function(env) ... end }
  `env` must already contain script/constant.lua.
]]

local M = {}

function M.install(env)
    local C = env
    local Card, Effect, Group = {}, {}, {}

    -- Effect/Group instances share one metatable; Card uses a per-card
    -- metatable (see new_card) so card_code_list stays card-local.
    Effect.__index = Effect
    Group.__index = Group

    local function is_number(v) return type(v) == "number" end
    local function is_function(v) return type(v) == "function" end

    local function arg_error(name, expected, got, argn)
        error(string.format(
            'Parameter %d should be "%s" (%s got %s)',
            argn or 1, expected, name, type(got)), 3)
    end

    local function need_number(name, v, argn)
        if not is_number(v) then arg_error(name, "Number", v, argn or 1) end
    end

    local function need_function(name, v, argn)
        if not is_function(v) then arg_error(name, "Function", v, argn or 1) end
    end

    local function need_table(name, v, argn)
        if type(v) ~= "table" then arg_error(name, "Table", v, argn or 1) end
    end

    -- ------------------------------------------------------------------
    -- Group
    -- ------------------------------------------------------------------
    function Group.new(list)
        return setmetatable({ cards = list or {}, cursor = 0 }, Group)
    end

    function Group:GetCount()
        return #self.cards
    end

    function Group:GetFirst()
        self.cursor = 1
        return self.cards[1]
    end

    function Group:GetNext()
        self.cursor = self.cursor + 1
        return self.cards[self.cursor]
    end

    function Group:ForEach(f, ...)
        for i = 1, #self.cards do
            f(self.cards[i], ...)
        end
    end

    local function build_exclusion(ex)
        local skip = {}
        if ex == nil then return skip end
        if type(ex) == "table" and ex.cards then
            for i = 1, #ex.cards do skip[ex.cards[i]] = true end
        else
            skip[ex] = true
        end
        return skip
    end

    function Group:Filter(f, ex, ...)
        local skip = build_exclusion(ex)
        local out = {}
        for i = 1, #self.cards do
            local c = self.cards[i]
            if not skip[c] and f(c, ...) then out[#out + 1] = c end
        end
        return Group.new(out)
    end

    function Group:FilterCount(f, ex, ...)
        local skip = build_exclusion(ex)
        local n = 0
        for i = 1, #self.cards do
            local c = self.cards[i]
            if not skip[c] and f(c, ...) then n = n + 1 end
        end
        return n
    end

    function Group:IsExists(f, count, ex, ...)
        for i = 1, #self.cards do
            if f(self.cards[i], ...) then return true end
        end
        return false
    end

    function Group:SearchCard(f, ...)
        for i = 1, #self.cards do
            local c = self.cards[i]
            if f(c, ...) then return c end
        end
        return nil
    end

    -- 保活标记（libgroup.cpp:948）：处理过程中让组里的卡别散场。真引擎里是给
    -- 每张卡挂一个「这次别走」的标志；加载期不会真处理效果，记个字段就行。
    function Group:KeepAlive()
        self.keep_alive = true
        return self
    end

    function Group:Remove(f, ex, ...)
        local skip = build_exclusion(ex)
        local keep = {}
        for i = 1, #self.cards do
            local c = self.cards[i]
            if skip[c] or not f(c, ...) then keep[#keep + 1] = c end
        end
        self.cards = keep
    end

    function Group:Select(tp, min, max, ex)
        if max == nil then max = min end
        local n = #self.cards
        if max > n then max = n end
        local out = {}
        for i = 1, max do out[i] = self.cards[i] end
        return Group.new(out)
    end

    function Group:SelectUnselect(unselect, tp, finishable, cancelable, min, max, ...)
        if max == nil then max = min or 1 end
        return self:Select(tp, min or 1, max)
    end

    -- Deterministic stand-in for the core's random pick (used by
    -- "banish a random card from the opponent's hand" style effects).
    function Group:RandomSelect(tp, min, max)
        if max == nil then max = min or 1 end
        local n = #self.cards
        if max > n then max = n end
        local out = {}
        for i = 1, max do out[i] = self.cards[i] end
        return Group.new(out)
    end

    function Group:GetSum(f, ...)
        local sum = 0
        for i = 1, #self.cards do
            local v = f(self.cards[i], ...)
            if v ~= nil then sum = sum + v end
        end
        return sum
    end

    function Group:GetClassCount(f, ...)
        local seen, n = {}, 0
        for i = 1, #self.cards do
            local v = f(self.cards[i], ...)
            if v ~= nil and not seen[v] then
                seen[v] = true
                n = n + 1
            end
        end
        return n
    end

    function Group:GetMin(f, ...)
        if #self.cards == 0 then return nil end
        local best
        local out = {}
        for i = 1, #self.cards do
            local v = f(self.cards[i], ...)
            if best == nil or v < best then
                best = v
                out = { self.cards[i] }
            elseif v == best then
                out[#out + 1] = self.cards[i]
            end
        end
        return Group.new(out), best
    end

    function Group:GetMax(f, ...)
        if #self.cards == 0 then return nil end
        local best
        local out = {}
        for i = 1, #self.cards do
            local v = f(self.cards[i], ...)
            if best == nil or v > best then
                best = v
                out = { self.cards[i] }
            elseif v == best then
                out[#out + 1] = self.cards[i]
            end
        end
        return Group.new(out), best
    end

    function Group:Clone()
        local out = {}
        for i = 1, #self.cards do out[i] = self.cards[i] end
        return Group.new(out)
    end

    function Group:Merge(g)
        for i = 1, #g.cards do
            self.cards[#self.cards + 1] = g.cards[i]
        end
    end

    function Group:Sub(g)
        local remove = {}
        for i = 1, #g.cards do remove[g.cards[i]] = true end
        local out = {}
        for i = 1, #self.cards do
            if not remove[self.cards[i]] then out[#out + 1] = self.cards[i] end
        end
        self.cards = out
    end

    function Group:Clear()
        self.cards = {}
        self.cursor = 0
    end

    function Group:AddCard(c)
        self.cards[#self.cards + 1] = c
    end

    function Group:RemoveCard(c)
        for i = #self.cards, 1, -1 do
            if self.cards[i] == c then table.remove(self.cards, i) end
        end
    end

    function Group:IsContains(c)
        for i = 1, #self.cards do
            if self.cards[i] == c then return true end
        end
        return false
    end

    -- Static constructor.
    function Group.CreateGroup() return Group.new({}) end
    function Group:DeleteGroup() self.cards = {} end

    -- ------------------------------------------------------------------
    -- Card
    -- ------------------------------------------------------------------
    local function new_card(o)
        o = o or {}
        o.effects = o.effects or {}
        o.code = o.code or 0
        o.id = o.id or o.code
        o.original_code = o.original_code or o.code
        o.type = o.type or 0
        o.original_type = o.original_type or o.type
        o.attribute = o.attribute or 0
        o.original_attribute = o.original_attribute or o.attribute
        o.race = o.race or 0
        o.original_race = o.original_race or o.race
        o.level = o.level or 0
        o.original_level = o.original_level or o.level
        o.rank = o.rank or 0
        o.original_rank = o.original_rank or o.rank
        o.link = o.link or 0
        o.original_link = o.original_link or o.link
        o.link_marker = o.link_marker or 0
        o.original_link_marker = o.original_link_marker or o.link_marker
        o.attack = o.attack or 0
        o.original_attack = o.original_attack or o.attack
        o.defense = o.defense or 0
        o.original_defense = o.original_defense or o.defense
        o.base_attack = o.base_attack or o.attack
        o.base_defense = o.base_defense or o.defense
        o.lscale = o.lscale or 0
        o.original_lscale = o.original_lscale or o.lscale
        o.rscale = o.rscale or 0
        o.original_rscale = o.original_rscale or o.rscale
        o.owner = o.owner or 0
        o.controler = o.controler or o.owner
        o.previous_controler = o.previous_controler or o.controler
        o.location = o.location or C.LOCATION_DECK
        o.previous_location = o.previous_location or o.location
        o.sequence = o.sequence or 0
        o.previous_sequence = o.previous_sequence or o.sequence
        o.position = o.position or C.POS_FACEUP_ATTACK
        o.previous_position = o.previous_position or o.position
        o.status = o.status or 0
        o.setcode = o.setcode or 0
        o.previous_setcode = o.previous_setcode or o.setcode
        o.summon_type = o.summon_type or 0
        o.special_summoned = o.special_summoned or false
        o.turn_on_field = o.turn_on_field or 0
        o.field_id = o.field_id or 0
        o.real_field_id = o.real_field_id or 0
        o.flag_effects = o.flag_effects or {}
        o.counters = o.counters or {}
        o.counter_limits = o.counter_limits or {}

        -- Each card gets its own metatable: utility.lua stores
        -- `card_code_list` / `material` on getmetatable(card).
        local mt = {}
        mt.__index = function(_, k)
            local v = Card[k]
            if v ~= nil then return v end
            return mt[k]
        end
        setmetatable(o, mt)
        return o
    end

    function Card:RegisterEffect(e)
        if type(e) ~= "table" or getmetatable(e) ~= Effect then
            error('Parameter 1 should be "Effect" (RegisterEffect)', 2)
        end
        if e.handler == nil then e.handler = self end
        self.effects[#self.effects + 1] = e
        return e
    end

    function Card:IsStatus(v) need_number("IsStatus", v); return (self.status & v) ~= 0 end
    function Card:IsType(v) need_number("IsType", v); return (self.type & v) ~= 0 end
    function Card:IsAllTypes(v) need_number("IsAllTypes", v); return (self.type & v) == v end
    function Card:IsRace(v) need_number("IsRace", v); return (self.race & v) ~= 0 end
    function Card:IsAttribute(v) need_number("IsAttribute", v); return (self.attribute & v) ~= 0 end

    function Card:IsCode(...)
        local n = select('#', ...)
        for i = 1, n do
            if self.code == (select(i, ...)) then return true end
        end
        return false
    end
    function Card:IsOriginalCodeRule(code) return self.original_code == code end

    function Card:IsSetCard(code)
        local sc = self.setcode
        if type(sc) == "table" then
            for i = 1, #sc do
                if sc[i] == code then return true end
            end
            return false
        end
        return sc == code
    end

    function Card:IsOriginalSetCard(code)
        local sc = self.previous_setcode
        if type(sc) == "table" then
            for i = 1, #sc do
                if sc[i] == code then return true end
            end
            return false
        end
        return sc == code
    end

    -- Link-material helpers used by procedure.lua's filters.
    function Card:IsLinkSetCard(code) return self:IsSetCard(code) end
    function Card:IsLinkType(v) need_number("IsLinkType", v); return (self.type & v) ~= 0 end
    function Card:IsLinkRace(v) need_number("IsLinkRace", v); return (self.race & v) ~= 0 end
    function Card:IsLinkAttribute(v) need_number("IsLinkAttribute", v); return (self.attribute & v) ~= 0 end
    function Card:IsLinkCode(code) return self.code == code end
    function Card:IsLink() return (self.type & C.TYPE_LINK) ~= 0 end

    -- Card-level counter limits (used by official counter cards).
    function Card:SetCounterLimit(counter, limit)
        need_number("SetCounterLimit", counter, 1)
        need_number("SetCounterLimit", limit, 2)
        self.counter_limits = self.counter_limits or {}
        self.counter_limits[counter] = limit
    end

    -- Card-level registration shortcuts.
    function Card:EnableReviveLimit() self.revive_limit = true end

    -- 计数器许可（libcard.cpp:3899）：允许这张卡承载某种指示物，第二个参数
    -- 是位置、可省。加载期只关心「调了不崩」，记下来就够。
    function Card:EnableCounterPermit(counter, location)
        need_number("EnableCounterPermit", counter)
        self.counter_permits = self.counter_permits or {}
        self.counter_permits[counter] = location or 0xff
    end
    function Card:SetUniqueOnField(unique, self_trigger, code)
        self.unique_on_field = true
        self.unique_code = code
    end
    function Card:SetSPSummonOnce(code) self.sp_summon_once = code end

    function Card:IsLocation(loc) need_number("IsLocation", loc); return (self.location & loc) ~= 0 end
    function Card:IsPosition(pos) need_number("IsPosition", pos); return (self.position & pos) ~= 0 end
    function Card:IsFaceup() return (self.position & C.POS_FACEUP) ~= 0 end
    function Card:IsFaceupEx()
        if (self.position & C.POS_FACEUP) ~= 0 then return true end
        return (self.location & (C.LOCATION_HAND + C.LOCATION_GRAVE + C.LOCATION_DECK)) ~= 0
    end
    function Card:IsFacedown() return (self.position & C.POS_FACEDOWN) ~= 0 end
    function Card:IsAttackPos() return (self.position & C.POS_ATTACK) ~= 0 end
    function Card:IsDefensePos() return (self.position & C.POS_DEFENSE) ~= 0 end
    function Card:IsRelateToEffect(e) return true end
    -- Chain-relation checks.  The mock never builds a real chain, so "is
    -- this card still tied to the resolving chain" is answered optimistically.
    function Card:IsRelateToChain(chain) return true end
    function Card:IsRelateToBattle() return false end

    function Card:IsCanBeSpecialSummoned(e, sumtype, tp, min, nolimit, pos, zone)
        return true
    end

    function Card:IsAbleToHand() return true end
    function Card:IsAbleToGrave() return true end
    function Card:IsAbleToRemove() return true end
    function Card:IsAbleToDeck() return true end
    function Card:IsAbleToExtra() return true end
    function Card:IsAbleToHandAsCost() return true end
    function Card:IsAbleToGraveAsCost() return true end
    function Card:IsAbleToRemoveAsCost() return true end
    function Card:IsAbleToDeckAsCost() return true end
    function Card:IsAbleToExtraAsCost() return true end
    function Card:IsAbleToDeckOrExtraAsCost() return true end
    function Card:IsSSetable() return true end
    function Card:IsReleasable() return true end
    function Card:IsLevel(v) need_number("IsLevel", v); return self.level == v end
    function Card:IsLevelBelow(v) need_number("IsLevelBelow", v); return self.level <= v end
    function Card:IsLevelAbove(v) need_number("IsLevelAbove", v); return self.level >= v end
    function Card:IsRankBelow(v) need_number("IsRankBelow", v); return self.rank <= v end
    function Card:IsRankAbove(v) need_number("IsRankAbove", v); return self.rank >= v end
    function Card:IsDiscardable() return true end
    function Card:SetMaterial(g) end
    function Card:CompleteProcedure() end

    function Card:IsSummonType(v) need_number("IsSummonType", v); return (self.summon_type & v) == v end
    function Card:IsDualState() return false end
    function Card:IsDisabled() return false end
    function Card:IsImmuneToEffect(e) return false end
    function Card:IsHasEffect(code) return false end
    -- Fusion procedure check.  The mock cannot resolve real material lists, so
    -- it reports "possible" by default; set `card.fusion_material_ok = false`
    -- on a test card to exercise the negative branch.
    function Card:CheckFusionMaterial(mg, gc, chkf, ...)
        if self.fusion_material_ok == false then return false end
        return true
    end
    function Card:IsCanBeFusionMaterial() return true end
    function Card:IsCanBeSynchroMaterial() return true end
    function Card:IsCanBeXyzMaterial() return true end
    function Card:IsCanBeLinkMaterial() return true end
    function Card:IsCanBeRitualMaterial() return true end
    function Card:IsControler(tp) return self.controler == tp end
    function Card:IsPreviousControler(tp) return self.previous_controler == tp end
    function Card:IsPreviousLocation(loc) return (self.previous_location & loc) ~= 0 end
    function Card:IsPreviousPosition(pos) return (self.previous_position & pos) ~= 0 end
    function Card:IsPreviousSetCard(code) return self.previous_setcode == code end

    function Card:GetCode() return self.code end
    function Card:GetOriginalCode() return self.original_code end
    function Card:GetOriginalCodeRule() return self.original_code end
    function Card:GetType() return self.type end
    function Card:GetOriginalType() return self.original_type end
    function Card:GetRace() return self.race end
    function Card:GetOriginalRace() return self.original_race end
    function Card:GetAttribute() return self.attribute end
    function Card:GetOriginalAttribute() return self.original_attribute end
    function Card:GetLevel() return self.level end
    function Card:GetOriginalLevel() return self.original_level end
    function Card:GetRank() return self.rank end
    function Card:GetOriginalRank() return self.original_rank end
    function Card:GetLink() return self.link end
    function Card:GetLinkMarker() return self.link_marker end
    function Card:GetOriginalLinkMarker() return self.original_link_marker end
    function Card:GetAttack() return self.attack end
    function Card:GetBaseAttack() return self.base_attack end
    function Card:GetDefense() return self.defense end
    function Card:GetBaseDefense() return self.base_defense end
    function Card:GetOwner() return self.owner end
    function Card:GetControler() return self.controler end
    function Card:GetPreviousControler() return self.previous_controler end
    function Card:GetLocation() return self.location end
    function Card:GetPreviousLocation() return self.previous_location end
    function Card:GetSequence() return self.sequence end
    function Card:GetPreviousSequence() return self.previous_sequence end
    function Card:GetPosition() return self.position end
    function Card:GetPreviousPosition() return self.previous_position end
    function Card:GetBattlePosition() return self.position end
    function Card:GetFieldID() return self.field_id end
    function Card:GetRealFieldID() return self.real_field_id end
    function Card:GetTurnID() return 0 end
    function Card:GetEquipGroup() return Group.new({}) end
    function Card:GetOverlayGroup() return Group.new({}) end
    function Card:GetOverlayCount() return 0 end
    function Card:CheckRemoveOverlayCard(tp, count, reason)
        need_number("CheckRemoveOverlayCard", count)
        return (self.overlays or 0) >= count
    end
    function Card:RemoveOverlayCard(tp, min, max, reason)
        need_number("RemoveOverlayCard", min)
        return min
    end
    function Card:GetLinkedGroup() return Group.new({}) end
    function Card:GetMutualLinkedGroup() return Group.new({}) end
    function Card:GetLinkedZone(tp) return 0 end
    function Card:RegisterFlagEffect(id, reset, prop, count, label)
        need_number("RegisterFlagEffect", id)
        self.flag_effects[id] = (self.flag_effects[id] or 0) + 1
        return self.flag_effects[id]
    end
    function Card:GetFlagEffect(id) return self.flag_effects[id] or 0 end
    function Card:GetFlagEffectLabel(id) return self.flag_effects[id] end
    function Card:GetCounter(counter) return self.counters[counter] or 0 end
    function Card:GetCardTarget() return nil end
    function Card:GetMaterial() return nil end
    function Card:GetMaterialCount() return 0 end
    function Card:GetEquipCount() return 0 end
    function Card:GetUnionCount() return 0 end
    function Card:GetSpecialSummonInfo(info) return nil end
    function Card:GetSummonLocation() return 0 end
    function Card:GetSummonType() return self.summon_type end
    function Card:GetReason() return 0 end
    function Card:GetReasonCard() return nil end
    function Card:GetReasonEffect() return nil end
    function Card:GetReasonPlayer() return 0 end

    -- ------------------------------------------------------------------
    -- Effect
    -- ------------------------------------------------------------------
    function Effect.CreateEffect(c)
        return setmetatable({ handler = c }, Effect)
    end

    function Effect.GlobalEffect()
        return setmetatable({}, Effect)
    end

    function Effect:SetCategory(v) need_number("SetCategory", v); self.category = v; return self end
    function Effect:SetType(v) need_number("SetType", v); self.type = v; return self end
    function Effect:SetCode(v) need_number("SetCode", v); self.code = v; return self end
    function Effect:SetRange(v) need_number("SetRange", v); self.range = v; return self end

    function Effect:SetCountLimit(n, ...)
        need_number("SetCountLimit", n)
        if n <= 0 then
            error(string.format('Parameter 1 should be positive (SetCountLimit got %d)', n), 2)
        end
        self.count_limit = n
        self.count_limit_extra = { ... }
        return self
    end

    function Effect:SetDescription(v) need_number("SetDescription", v); self.description = v; return self end
    function Effect:SetTarget(f) need_function("SetTarget", f); self.target = f; return self end
    function Effect:SetOperation(f) need_function("SetOperation", f); self.operation = f; return self end
    function Effect:SetCost(f) need_function("SetCost", f); self.cost = f; return self end
    function Effect:SetCondition(f) need_function("SetCondition", f); self.condition = f; return self end
    function Effect:SetProperty(v) need_number("SetProperty", v); self.property = v; return self end

    function Effect:SetTargetRange(l1, l2)
        need_number("SetTargetRange", l1, 1)
        need_number("SetTargetRange", l2, 2)
        self.target_range_l, self.target_range_r = l1, l2
        return self
    end

    function Effect:SetAbsoluteRange(l1, l2)
        need_number("SetAbsoluteRange", l1, 1)
        need_number("SetAbsoluteRange", l2, 2)
        self.absolute_range_l, self.absolute_range_r = l1, l2
        return self
    end

    function Effect:SetValue(v)
        if not is_number(v) and not is_function(v) and type(v) ~= "boolean" then
            arg_error("SetValue", "Number|Function", v, 1)
        end
        self.value = v
        return self
    end

    function Effect:SetLabel(v) need_number("SetLabel", v); self.label = v; return self end
    function Effect:SetLabelObject(v) need_table("SetLabelObject", v); self.label_object = v; return self end
    function Effect:SetReset(v) need_number("SetReset", v); self.reset = v; return self end
    function Effect:SetOwnerPlayer(v) need_number("SetOwnerPlayer", v); self.owner_player = v; return self end
    function Effect:SetFlagEffect(v) need_number("SetFlagEffect", v); self.flag_effect = v; return self end
    function Effect:SetHint(v) need_number("SetHint", v); self.hint = v; return self end
    function Effect:SetHintTiming(v, ...)
        need_number("SetHintTiming", v, 1)
        self.hint_timing = v
        self.hint_timing_extra = { ... }
        return self
    end
    function Effect:SetCardTarget(v) need_table("SetCardTarget", v); self.card_target = v; return self end

    function Effect:Clone()
        local copy = {}
        for k, v in pairs(self) do copy[k] = v end
        return setmetatable(copy, Effect)
    end

    function Effect:GetHandler() return self.handler end
    function Effect:GetHandlerPlayer()
        return self.handler and self.handler:GetControler() or 0
    end
    function Effect:GetOwner() return self.handler end
    function Effect:GetType() return self.type end
    function Effect:GetCode() return self.code end
    function Effect:GetRange() return self.range end
    function Effect:GetCategory() return self.category end
    function Effect:GetProperty() return self.property end
    function Effect:GetDescription() return self.description end
    function Effect:GetTarget() return self.target end
    function Effect:GetOperation() return self.operation end
    function Effect:GetCondition() return self.condition end
    function Effect:GetCost() return self.cost end
    function Effect:GetValue() return self.value end
    function Effect:GetLabel() return self.label end
    function Effect:GetLabelObject() return self.label_object end
    function Effect:GetReset() return self.reset end
    function Effect:GetCountLimit() return self.count_limit end
    function Effect:GetOwnerPlayer() return self.owner_player end
    function Effect:GetFlagEffect() return self.flag_effect end
    function Effect:GetHint() return self.hint end
    function Effect:GetHintTiming() return self.hint_timing end
    function Effect:GetCardTarget() return self.card_target end
    function Effect:GetTargetRange() return self.target_range_l or 0, self.target_range_r or 0 end
    function Effect:GetAbsoluteRange() return self.absolute_range_l or 0, self.absolute_range_r or 0 end
    function Effect:GetActivateLocation() return 0 end
    function Effect:GetActivateSequence() return 0 end

    function Effect:IsHasType(v) need_number("IsHasType", v); return ((self.type or 0) & v) ~= 0 end
    function Effect:IsHasCategory(v) need_number("IsHasCategory", v); return ((self.category or 0) & v) ~= 0 end
    function Effect:IsHasProperty(v) need_number("IsHasProperty", v); return ((self.property or 0) & v) ~= 0 end
    function Effect:IsHasRange(v) need_number("IsHasRange", v); return ((self.range or 0) & v) ~= 0 end
    function Effect:IsHasCode(v) return self.code == v end
    function Effect:IsActiveType(v) need_number("IsActiveType", v); return ((self.type or 0) & v) ~= 0 end
    function Effect:IsHasFlagEffect() return false end
    function Effect:IsRelateToEffect(e) return true end
    function Effect:CheckCountLimit(tp) return true end

    -- ------------------------------------------------------------------
    -- Duel
    -- ------------------------------------------------------------------
    local Duel = {}

    local function empty_group() return Group.new({}) end

    function Duel.GetFieldGroup(tp, loc1, loc2) return empty_group() end
    function Duel.GetFieldGroupCount(tp, loc1, loc2) return 0 end
    function Duel.GetMatchingGroup(f, tp, loc1, loc2, ex, ...) return empty_group() end
    function Duel.GetMatchingGroupCount(f, tp, loc1, loc2, ex, ...) return 0 end
    function Duel.GetFusionMaterial(tp) return empty_group() end
    function Duel.SelectFusionMaterial(tp, tc, mg, ...) return empty_group() end
    function Duel.GetHand(tp) return empty_group() end
    function Duel.GetGrave(tp) return empty_group() end
    function Duel.GetDeck(tp) return empty_group() end
    function Duel.GetExtraDeck(tp) return empty_group() end
    function Duel.GetRemoved(tp) return empty_group() end
    function Duel.GetFieldCard(tp, loc, seq) return nil end
    function Duel.GetDecktopGroup(tp, n) return empty_group() end
    function Duel.GetExtraTopGroup(tp, n) return empty_group() end
    function Duel.GetOverlayGroup(tp, loc, seq) return empty_group() end
    function Duel.GetReleaseGroup(tp, ex) return empty_group() end
    function Duel.GetBattledGroup(tp) return empty_group() end
    function Duel.GetOperatedGroup() return empty_group() end
    function Duel.GetOperatedGroupCount() return 0 end
    function Duel.GetTargets() return empty_group() end
    function Duel.GetFirstTarget() return nil end
    function Duel.GetTargetsRelateToChain(chain) return empty_group() end
    function Duel.GetTarget() return nil end

    function Duel.GetLocationCount(tp, loc) return 5 end
    function Duel.GetLocationCountFromEx(tp, tp2, c, ...) return 15 end
    function Duel.GetMZoneCount(tp, c, ...) return 5 end
    function Duel.GetSZoneCount(tp, c, ...) return 5 end
    function Duel.GetUsableMZoneCount(tp) return 5 end
    function Duel.GetPlayerCount() return 2 end

    function Duel.IsExistingMatchingCard(f, tp, loc1, loc2, count, ex, ...) return false end
    function Duel.IsExistingTarget(f, tp, loc1, loc2, count, ex, ...) return false end
    function Duel.SelectMatchingCard(tp, f, tp2, loc1, loc2, min, max, ex, ...) return empty_group() end
    function Duel.SelectTarget(tp, f, tp2, loc1, loc2, min, max, ex, ...) return empty_group() end
    function Duel.SelectCard(tp, f, tp2, loc1, loc2, min, max, ex, ...) return empty_group() end
    function Duel.SelectCardsFromCodes(tp, min, max, ...) return empty_group() end
    function Duel.SelectYesNo(tp, desc) return false end
    function Duel.SelectEffectYesNo(tp, c, desc) return false end
    function Duel.SelectOption(tp, ...) return 0 end
    function Duel.SelectSequence(tp, ...) return 0 end
    function Duel.SelectPosition(tp, c, ...) return 0 end
    function Duel.SelectDisableField(tp, ...) return 0 end
    function Duel.AnnounceCard(tp, ...) return 0 end
    function Duel.AnnounceType(tp, ...) return 0 end
    function Duel.AnnounceRace(tp, ...) return 0 end
    function Duel.AnnounceAttribute(tp, ...) return 0 end
    function Duel.AnnounceNumber(tp, ...) return 0 end
    function Duel.AnnounceLevel(tp, ...) return 0 end
    function Duel.AnnounceCardFilter(tp, ...) return 0 end

    function Duel.GetTurnPlayer() return 0 end
    function Duel.GetTurnCount() return 1 end
    function Duel.SetLP(tp, lp) end
    function Duel.GetTurnID() return 1 end
    function Duel.GetLP(tp) return 8000 end
    function Duel.GetStartingLP(tp) return 8000 end
    function Duel.GetStartingDrawCount(tp) return 5 end
    function Duel.GetDrawCountPerTurn(tp) return 1 end
    function Duel.GetCurrentPhase() return C.PHASE_MAIN1 end
    function Duel.GetDuelPhase() return 0 end
    function Duel.IsMainPhase() return true end
    function Duel.IsBattlePhase() return false end
    function Duel.IsPhase(p) return p == C.PHASE_MAIN1 end
    function Duel.GetRule() return 0 end
    function Duel.IsDuelType(t) return false end
    function Duel.GetPuzzle() return false end
    function Duel.SetPuzzle(v) end

    function Duel.GetFlagEffect(tp, code) return 0 end
    function Duel.GetFlagEffectLabel(tp, code) return nil end
    function Duel.SetFlagEffectLabel(tp, code, label) end
    function Duel.RegisterFlagEffect(tp, code, reset, prop, count) return 0 end

    -- 全局标志（libduel.cpp:5359），例如 GLOBALFLAG_SELF_TOGRAVE。
    -- 它影响的是对局中的行为，加载期记一下即可。
    function Duel.EnableGlobalFlag(flag)
        need_number("EnableGlobalFlag", flag)
        Duel.global_flags = Duel.global_flags or {}
        Duel.global_flags[flag] = true
    end
    function Duel.RegisterEffect(e, tp) end
    function Duel.IsPlayerAffectedByEffect(tp, code) return nil end
    function Duel.IsPlayerCanRemove(tp) return true end
    -- "must use X as material" bookkeeping (Auxiliary.MustMaterialCheck).
    function Duel.GetMustMaterial(tp, code) return empty_group() end
    function Duel.CheckMustMaterial(tp, v, code) return true end
    function Duel.IsEnvironmentAffectedByEffect(code) return nil end

    function Duel.Hint(...) end
    function Duel.HintSelection(g) end
    function Duel.SetOperationInfo(...) end
    function Duel.ClearOperationInfo() end
    function Duel.SetTargetCard(g) end
    function Duel.SetTargetPlayer(tp) end
    function Duel.SetTargetParam(v) end
    function Duel.SetTargetCount(v) end
    function Duel.SetTargetProperty(v) end
    function Duel.SetTargetPosition(v) end
    function Duel.SetTargetLocation(v) end

    function Duel.GetChainInfo(chain, ...) return 0 end
    function Duel.GetChainCount() return 0 end
    function Duel.GetCurrentChain() return 0 end
    function Duel.GetChainLink() return 0 end
    function Duel.GetChainEvent() return nil end
    function Duel.GetChainTarget() return nil end
    function Duel.GetChainMaterial(tp) return nil end
    function Duel.GetActivateLocation() return 0 end
    function Duel.GetActivateSequence() return 0 end
    function Duel.CheckEvent(ev, ...) return false end

    function Duel.SendtoHand(g, tp, reason) return 1 end
    function Duel.SendtoGrave(g, reason) return 1 end
    function Duel.SendtoDeck(g, tp, seq, reason) return 1 end
    function Duel.SendtoExtra(g, reason) return 1 end
    function Duel.Remove(g, pos, reason) return 1 end
    function Duel.Destroy(g, reason, dest) return 1 end
    function Duel.Release(g, reason) return 1 end
    function Duel.SpecialSummon(g, sumtype, tp, tp2, min, nolimit, pos, zone) return true end
    function Duel.SpecialSummonStep(g, sumtype, tp, tp2, min, nolimit, pos, zone) return true end
    function Duel.SpecialSummonComplete() end
    function Duel.BreakEffect() end
    function Duel.Summon(g, min, tp, ...) return true end
    function Duel.SetCard(g, tp, ...) return true end
    function Duel.SSet(tp, g, min, max) return g end
    function Duel.Equip(tp, c, target, ...) return true end
    function Duel.MoveSequence(c, seq) end
    function Duel.ChangePosition(g, ...) return 1 end
    function Duel.ChangeToAttack(c, ...) return true end
    function Duel.ChangeToDefense(c, ...) return true end
    function Duel.IsChainNegatable(chain) return true end
    function Duel.NegateEffect(chain) return true end
    function Duel.NegateActivation(chain) return true end
    function Duel.NegateSummon(g) return true end
    function Duel.NegateRelatedChain(c, reset) end
    function Duel.RaiseEvent(...) end
    function Duel.RaiseSingleEvent(...) end

    function Duel.Damage(tp, v, reason) return 0 end
    function Duel.Recover(tp, v, reason) return 0 end
    function Duel.Draw(tp, n, reason) return n end
    function Duel.PayLPCost(tp, v) return true end
    function Duel.CheckLPCost(tp, v) return true end
    function Duel.GetBattleDamage(tp) return 0 end
    function Duel.ChangeBattleDamage(tp, v) end
    function Duel.GetActivityCount(tp, activity) return 0 end
    function Duel.AddCustomActivityCounter(code, activity, f) end
    function Duel.GetCustomActivityCounter(code) return 0 end
    function Duel.GetCustomActivityCount(code, tp) return 0 end

    function Duel.CheckReleaseGroup(tp, f, count, ex, ...) return false end
    function Duel.CheckReleaseGroupEx(tp, f, count, ex, ...) return false end
    function Duel.CheckReleaseGroupCost(tp, f, count, ...) return false end
    function Duel.GetAttacker() return nil end
    function Duel.GetAttackTarget() return nil end
    function Duel.GetBattleMonster(tp) return nil end

    function Duel.GetFieldID() return 0 end
    function Duel.GetRealFieldID() return 0 end
    function Duel.GetSummonType() return 0 end
    function Duel.GetSummonLocation() return 0 end
    function Duel.GetTurnOnField() return 0 end
    function Duel.GetCounter(tp, loc, seq, counter) return 0 end
    function Duel.GetReason() return 0 end
    function Duel.GetReasonCard() return nil end
    function Duel.GetReasonEffect() return nil end
    function Duel.GetReasonPlayer() return 0 end
    function Duel.GetControl() return false end
    function Duel.GetControler() return 0 end
    function Duel.GetOwner() return 0 end
    function Duel.GetPreviousControler() return 0 end
    function Duel.GetPreviousLocation() return 0 end
    function Duel.GetPreviousPosition() return 0 end
    function Duel.GetPreviousSequence() return 0 end

    function Duel.SortDecktop(tp, tp2, n) end
    function Duel.ShuffleDeck(tp) end
    function Duel.ReverseDeck(tp) end
    function Duel.SwapDeckSequence(tp) end
    function Duel.ConfirmCards(tp, g) end
    function Duel.ConfirmDecktop(tp, n) end
    function Duel.ConfirmExtratop(tp, n) end
    function Duel.AdjustInstantly(c) end
    function Duel.AdjustAll() end
    function Duel.Win(tp, reason) end
    function Duel.ChangeAttackTarget(c) end
    function Duel.ChangeChainOperation(chain, f) end
    function Duel.ChangeTargetCard(chain, g) end
    function Duel.ChangeTargetPlayer(chain, tp) end
    function Duel.ChangeTargetParam(chain, v) end

    function Duel.GetTargetCount() return 0 end
    function Duel.GetTargetPlayer() return 0 end
    function Duel.GetTargetParam() return 0 end
    function Duel.GetTargetPosition() return 0 end
    function Duel.GetTargetProperty() return 0 end
    function Duel.GetTargetLocation() return 0 end

    -- ------------------------------------------------------------------
    -- Debug (puzzle scripts / test hooks)
    -- ------------------------------------------------------------------
    local Debug = setmetatable({}, {
        __index = function() return function() end end,
    })

    function Debug.ShowHint(msg) end
    function Debug.ReloadFieldBegin(flag, rule) end
    function Debug.ReloadFieldEnd() end
    function Debug.AddCard(code, owner, controller, loc, seq, pos) return new_card({ code = code, owner = owner, controler = controller, location = loc, sequence = seq, position = pos }) end
    function Debug.SetPlayerInfo(tp, lp, startcount, drawcount) end
    function Debug.SetAIName(name) end
    function Debug.BeginPuzzle() end
    function Debug.Register(...) end
    function Debug.PreloadCard(code) end
    function Debug.SetStartLP(tp, lp) end
    function Debug.SetStartDraw(tp, n) end
    function Debug.SetStartHand(tp, n) end

    -- ------------------------------------------------------------------
    -- Exports
    -- ------------------------------------------------------------------
    env.Card = Card
    env.Effect = Effect
    env.Group = Group
    env.Duel = Duel
    env.Debug = Debug

    return {
        Card = Card,
        Effect = Effect,
        Group = Group,
        Duel = Duel,
        Debug = Debug,
        newCard = new_card,
        newGroup = function(list) return Group.new(list or {}) end,
    }
end

return M
