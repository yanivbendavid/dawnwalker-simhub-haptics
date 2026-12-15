-- Dawnwalker Haptics: UE4SS mod for The Blood of Dawnwalker.
-- Turns game events into lines "seq|kind|intensity" in haptics.txt (next to this mod),
-- which the SimHub plugin "Dawnwalker Haptics" plays on your bass shakers.
-- kinds: dealt (you hit something), taken (you got hit), spell (you cast), event (big moments)
--
-- Sources, in order of trust:
--   1. Controller rumble the game asks for (ClientPlayForceFeedback) - named effect assets
--   2. Camera shakes (ClientStartCameraShake / StartCameraShake)      - named shake classes
--   3. Unreal damage events (ReceiveAnyDamage)                        - if the game uses them
--   4. Gameplay abilities activated by the player (spells)            - if the game uses GAS
-- Every name seen is written to discovery.log so the rules below can be tuned.

local VERSION = "0.3"

-- Sniffer: find the game's own combat functions by name, hook them all and
-- log which ones fire (and on whom) to discovery.log. Turn off once mapped.
local SNIFF = false
local SNIFF_DELAY_MS = 15000
local SNIFF_MAX_HOOKS = 250

---------------------------------------------------------------------------
-- Rules: first match wins. Patterns are Lua patterns, matched lower-case
-- against the effect / shake / ability name.
---------------------------------------------------------------------------
local RULES = {
    -- names seen in The Blood of Dawnwalker (2026-12-15 session)
    -- AA_ = vampire abilities: casting/grab = spell, landing the hit = your hit
    { pat = "aa_.*gettingfree",    kind = nil },
    { pat = "aa_.*sway",           kind = nil },
    { pat = "aa_.*start",          kind = "spell", i = 0.9 },
    { pat = "aa_.*grab",           kind = "spell", i = 1.0 },
    { pat = "aa_.*hit",            kind = "dealt", i = 1.0 },
    { pat = "aa_.*push",           kind = "dealt", i = 0.8 },
    { pat = "aa_",                 kind = "spell", i = 0.7 },
    { pat = "dawnwalkervampire",   kind = "spell", i = 1.0 },  -- vampire weapon art
    { pat = "weaponartcamera",     kind = "dealt", i = 1.0 },  -- weapon art slow-mo
    { pat = "parryimpact",         kind = "dealt", i = 1.0 },
    { pat = "criticalstrike",      kind = "dealt", i = 1.0 },
    { pat = "enemy_stomp",         kind = "event", i = 0.7 },
    { pat = "combatcamerashake",   kind = "taken", i = 0.7 },  -- guess; check discovery.log

    { pat = "death",      kind = "event", i = 1.0 },
    { pat = "boss",       kind = "event", i = 1.0 },
    { pat = "explos",     kind = "event", i = 1.0 },
    { pat = "transform",  kind = "event", i = 1.0 },
    { pat = "cinematic",  kind = "event", i = 0.9 },
    { pat = "cutscene",   kind = "event", i = 0.9 },
    { pat = "story",      kind = "event", i = 0.9 },
    { pat = "quake",      kind = "event", i = 1.0 },
    { pat = "roar",       kind = "event", i = 0.9 },
    { pat = "levelup",    kind = "event", i = 0.8 },
    { pat = "level_up",   kind = "event", i = 0.8 },
    { pat = "door",       kind = "event", i = 0.6 },

    { pat = "spell",      kind = "spell", i = 0.9 },
    { pat = "magic",      kind = "spell", i = 0.9 },
    { pat = "cast",       kind = "spell", i = 0.9 },
    { pat = "ritual",     kind = "spell", i = 1.0 },
    { pat = "blood",      kind = "spell", i = 0.9 },
    { pat = "vampir",     kind = "spell", i = 0.9 },
    { pat = "ability",    kind = "spell", i = 0.8 },
    { pat = "power",      kind = "spell", i = 0.8 },

    { pat = "hurt",       kind = "taken", i = 0.9 },
    { pat = "damaged",    kind = "taken", i = 0.9 },
    { pat = "takehit",    kind = "taken", i = 0.9 },
    { pat = "take_hit",   kind = "taken", i = 0.9 },
    { pat = "gethit",     kind = "taken", i = 0.9 },
    { pat = "get_hit",    kind = "taken", i = 0.9 },
    { pat = "hitreact",   kind = "taken", i = 0.9 },
    { pat = "knockdown",  kind = "taken", i = 1.0 },
    { pat = "stagger",    kind = "taken", i = 0.8 },
    { pat = "player.*hit",kind = "taken", i = 0.9 },

    { pat = "parry",      kind = "dealt", i = 1.0 },
    { pat = "block",      kind = "dealt", i = 0.7 },
    { pat = "finisher",   kind = "dealt", i = 1.0 },
    { pat = "execut",     kind = "dealt", i = 1.0 },
    { pat = "heavy",      kind = "dealt", i = 1.0 },
    { pat = "impact",     kind = "dealt", i = 0.8 },
    { pat = "attack",     kind = "dealt", i = 0.8 },
    { pat = "hit",        kind = "dealt", i = 0.8 },
    { pat = "weapon",     kind = "dealt", i = 0.7 },
}

local MIN_GAP = { dealt = 0.06, taken = 0.10, spell = 0.25, event = 0.6 }  -- seconds, per kind
local KEEP_LINES = 8

---------------------------------------------------------------------------
local function modDir()
    local src = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("\\", "/")
    return (src:match("^(.*)/Scripts/[^/]*$") or ".") .. "/"
end
local DIR = modDir()
local OUT_FILE = DIR .. "haptics.txt"
local DISC_FILE = DIR .. "discovery.log"

-- numbers keep rising across game restarts; the session line tells SimHub a new run started
local SESSION = tostring(os.time())
local seq = os.time() * 100
local recent = {}
local lastAt = {}
local seen = {}

local function now() return os.clock() end

local function log(msg) print("[DawnwalkerHaptics] " .. msg .. "\n") end

local function discover(source, name, result)
    local key = source .. "|" .. name
    if seen[key] then return end
    seen[key] = true
    local f = io.open(DISC_FILE, "a")
    if f then
        f:write(string.format("%s\t%s\t%s\t-> %s\n", os.date("%H:%M:%S"), source, name, result or "ignored"))
        f:close()
    end
end

local function emit(kind, intensity)
    local t = now()
    if lastAt[kind] and t - lastAt[kind] < (MIN_GAP[kind] or 0.05) then return end
    lastAt[kind] = t
    seq = seq + 1
    intensity = math.max(0.05, math.min(1, intensity or 1))
    recent[#recent + 1] = string.format("%d|%s|%.3f", seq, kind, intensity)
    while #recent > KEEP_LINES do table.remove(recent, 1) end
    local f = io.open(OUT_FILE, "w")
    if f then f:write("session|" .. SESSION .. "\n", table.concat(recent, "\n"), "\n"); f:close() end
end

local function classify(name)
    local n = string.lower(name or "")
    for _, r in ipairs(RULES) do
        if n:find(r.pat) then return r.kind, r.i end
    end
    return nil
end

local function handleNamed(source, name, scale)
    local kind, i = classify(name)
    discover(source, name, kind)
    if kind then emit(kind, (i or 1) * (scale or 1)) end
end

local function safeName(obj)
    local ok, n = pcall(function()
        if obj == nil or not obj:IsValid() then return nil end
        return obj:GetFName():ToString()
    end)
    return ok and n or nil
end

local function getParam(p)
    local ok, v = pcall(function() return p:get() end)
    if ok then return v end
    return p
end

local function playerPawn()
    local ok, pawn = pcall(function()
        local pc = FindFirstOf("PlayerController")
        if pc and pc:IsValid() then return pc.Pawn end
    end)
    if ok and pawn and pawn:IsValid() then return pawn end
    return nil
end

local function sameObj(a, b)
    if a == nil or b == nil then return false end
    local ok, r = pcall(function() return a:IsValid() and b:IsValid() and a:GetAddress() == b:GetAddress() end)
    return ok and r
end

---------------------------------------------------------------------------
-- Hooks (each one is optional; failures are logged and skipped)
---------------------------------------------------------------------------
local hooked = {}
local function tryHook(path, fn)
    local ok, err = pcall(RegisterHook, path, fn)
    hooked[#hooked + 1] = (ok and "OK   " or "FAIL ") .. path
    if not ok then log("hook failed " .. path .. ": " .. tostring(err)) end
end

-- 1. Controller rumble
tryHook("/Script/Engine.PlayerController:ClientPlayForceFeedback_Internal", function(self, effect, params)
    handleNamed("rumble", safeName(getParam(effect)) or "?", 1.0)
end)

-- 2. Camera shakes
local function shakeHook(source)
    return function(self, shake, scale)
        local cls = getParam(shake)
        local s = tonumber(getParam(scale)) or 1
        handleNamed(source, safeName(cls) or "?", math.max(0.3, math.min(1, s)))
    end
end
tryHook("/Script/Engine.PlayerController:ClientStartCameraShake", shakeHook("camshake"))
tryHook("/Script/Engine.PlayerCameraManager:StartCameraShake", shakeHook("camshake"))

-- 3. Unreal damage events: works out direction from who was hit.
tryHook("/Script/Engine.Actor:ReceiveAnyDamage", function(self, damage, dmgType, instigator, causer)
    local victim = getParam(self)
    local amount = tonumber(getParam(damage)) or 10
    local pawn = playerPawn()
    if pawn == nil then return end
    local inten = math.min(1, 0.35 + amount / 60)
    if sameObj(victim, pawn) then
        discover("damage", "player took " .. string.format("%.0f", amount), "taken")
        emit("taken", inten)
    else
        local causerObj = getParam(causer)
        local instObj = getParam(instigator)
        local pc = FindFirstOf("PlayerController")
        if sameObj(causerObj, pawn) or sameObj(instObj, pc) then
            discover("damage", "player dealt to " .. (safeName(victim) or "?"), "dealt")
            emit("dealt", inten)
        end
    end
end)

-- 4. Gameplay abilities started by the player (spells, if the game uses GAS)
tryHook("/Script/GameplayAbilities.GameplayAbility:K2_ActivateAbility", function(self)
    local ability = getParam(self)
    local name = safeName(ability) or "?"
    local ok, isPlayer = pcall(function()
        local pawn = playerPawn()
        return pawn ~= nil and sameObj(ability:GetAvatarActorFromActorInfo(), pawn)
    end)
    if ok and isPlayer then handleNamed("ability", name, 1.0) else discover("ability(npc)", name, nil) end
end)

---------------------------------------------------------------------------
-- The game's own functions (found by the sniffer, 2026-12-15).
-- who: "player" = only when it happens on/for the player,
--      "split"  = player -> kindP, anyone else -> kindO
---------------------------------------------------------------------------
local GAME_HOOKS = {
    -- hits (both directions)
    { "/Script/Dawnwalker.CharacterSoundsComponent:OnInstantDamageReceived", "split", "taken", 1.0, "dealt", 0.9 },
    { "/Script/Dawnwalker.DawnwalkerCharacterBase:OnInstantDamageReceived",  "split", "taken", 1.0, "dealt", 0.9 },
    { "/Script/DogwoodCombat.CombatComponentBase:OnHitboxOverlap",           "split", "dealt", 0.8, "taken", 0.9 },
    { "/Game/_Dawnwalker/Blueprints/Items/Base/BP_Weapon_New.BP_Weapon_New_C:OnWeaponHit", "weapon", "dealt", 0.8, "taken", 0.9 },
    { "/Game/_Dawnwalker/AI/StateTree/Tasks/Combat/STT_Combat_SendSuccessfulHitEventToAttacker.STT_Combat_SendSuccessfulHitEventToAttacker_C:ExecuteUbergraph_STT_Combat_SendSuccessfulHitEventToAttacker", "any", "taken", 1.0 },
    -- your combat sounds = your impacts
    { "/Script/Dawnwalker.AudioPlayerCombatComponent:OnHitImpact",         "any", "dealt", 0.9 },
    { "/Script/Dawnwalker.AudioPlayerCombatComponent:OnParryImpact",       "any", "dealt", 1.0 },
    { "/Script/Dawnwalker.AudioPlayerCombatComponent:OnAttackParryImpact", "any", "taken", 0.7 },
    { "/Script/Dawnwalker.AudioPlayerCombatComponent:OnBlockImpact",       "any", "taken", 0.6 },
    { "/Script/Dawnwalker.AudioPlayerCombatComponent:OnOmniBlockImpact",   "any", "taken", 0.6 },
    { "/Script/DogwoodCombat.CombatFocusComponent:ExecuteFinisherAbility", "player", "dealt", 1.0 },
    { "/Script/DogwoodCombat.CombatSubsystem:OnNewAICharacterPreDeath",    "any", "dealt", 1.0 },   -- enemy killed
    -- spells, powers, abilities
    { "/Game/_Dawnwalker/Combat/Focus/GA_PassiveFocusAbilityBase.GA_PassiveFocusAbilityBase_C:K2_ActivateAbility", "player", "spell", 0.9 },
    { "/Script/DogwoodCombat.CombatFocusComponent:ExecuteInstantAbility",  "player", "spell", 1.0 },
    { "/Script/Dawnwalker.AudioCharacterEnvironmentComponent:OnCombatFocusStarted", "player", "spell", 1.0 },
    { "/Script/Dawnwalker.DWCharacterShadowstepComponent:StartShadowstep", "player", "spell", 0.9 },
    { "/Script/DogwoodWorld.RuneActor:RuneDispelled",                      "any", "spell", 0.9 },
    -- story / big moments
    { "/Script/Dawnwalker.AudioCharacterEnvironmentComponent:OnPlayerFormChanged", "player", "event", 1.0 },  -- human <-> vampire
    { "/Script/DogwoodCombat.PlayerCombatComponent:OnPreCharacterDeath",   "any", "event", 1.0 },   -- you died
    { "/Script/Dawnwalker.DawnwalkerGameStateBase:OnQuestAdded",           "any", "event", 0.7 },
    { "/Script/Dawnwalker.DawnwalkerGameStateBase:OnQuestEnded",           "any", "event", 1.0 },
    { "/Script/Dawnwalker.DawnwalkerFormationGroup:OnCinematicStarted",    "any", "event", 0.8 },
    { "/Script/Dawnwalker.CinematicWidget:ShowWidget",                     "any", "event", 0.8 },
    { "/Script/Dawnwalker.DawnwalkerDialogueSubsystem:OnCombatStarted",    "any", "event", 0.6 },
    { "/Script/Dawnwalker.DawnwalkerCharacterBase:OnResurrection",         "player", "event", 0.9 },
}

local gameHookStats = {}   -- path -> { ok, n, emitted }
local pawnCache, pawnCacheAt = nil, 0
local function cachedPlayerPawn()
    local t = os.time()
    if t - pawnCacheAt >= 2 or pawnCache == nil then pawnCache = playerPawn(); pawnCacheAt = t end
    return pawnCache
end

local function isPlayersThing(obj, pawn)
    if pawn == nil or obj == nil then return false end
    if sameObj(obj, pawn) then return true end
    local ok, r = pcall(function()
        local o = obj:GetOuter()
        for _ = 1, 3 do
            if o == nil or not o:IsValid() then return false end
            if o:GetAddress() == pawn:GetAddress() then return true end
            o = o:GetOuter()
        end
        return false
    end)
    return ok and r
end

local function weaponIsPlayers(obj, pawn)
    if pawn == nil or obj == nil then return false end
    local ok, r = pcall(function()
        local owner = obj:GetOwner()   -- weapons are actors
        if owner ~= nil and owner:IsValid() and owner:GetAddress() == pawn:GetAddress() then return true end
        local inst = obj.Instigator
        return inst ~= nil and inst:IsValid() and inst:GetAddress() == pawn:GetAddress()
    end)
    return ok and r
end

local function writeGameHookReport()
    local f = io.open(DIR .. "gamehooks.log", "w")
    if not f then return end
    f:write("# DawnwalkerHaptics game hooks " .. os.date("%H:%M:%S") .. "\n# hooked\tcalls\temitted\tfunction\n")
    for _, h in ipairs(GAME_HOOKS) do
        local s = gameHookStats[h[1]] or { ok = false, n = 0, emitted = 0 }
        f:write(string.format("%s\t%d\t%d\t%s\n", s.ok and "yes" or "no", s.n, s.emitted, h[1]))
    end
    f:close()
end

local gameReportAt = 0
local function gameHookCallback(h)
    local path, who, kindA, iA, kindB, iB = h[1], h[2], h[3], h[4], h[5], h[6]
    return function(self)
        local s = gameHookStats[path]
        s.n = s.n + 1
        local kind, inten
        if who == "any" then
            kind, inten = kindA, iA
        else
            local pawn = cachedPlayerPawn()
            local obj = getParam(self)
            local mine = (who == "weapon") and weaponIsPlayers(obj, pawn) or isPlayersThing(obj, pawn)
            if who == "player" then
                if mine then kind, inten = kindA, iA end
            elseif mine then kind, inten = kindA, iA
            else kind, inten = kindB, iB end
        end
        if kind then s.emitted = s.emitted + 1; emit(kind, inten) end
        local t = os.time()
        if t - gameReportAt >= 15 then gameReportAt = t; writeGameHookReport() end
    end
end

local function registerGameHooks()
    local pending = 0
    for _, h in ipairs(GAME_HOOKS) do
        local s = gameHookStats[h[1]]
        if s == nil then s = { ok = false, n = 0, emitted = 0 }; gameHookStats[h[1]] = s end
        if not s.ok then
            -- blueprint functions only exist once their blueprint is loaded: check first
            local exists = pcall(function()
                local fobj = StaticFindObject(h[1])
                if fobj == nil or not fobj:IsValid() then error("not loaded") end
            end)
            if exists and pcall(RegisterHook, h[1], gameHookCallback(h)) then
                s.ok = true
            else
                pending = pending + 1
            end
        end
    end
    writeGameHookReport()
    return pending
end

-- retry every 10 s until every hook is in (blueprints load when you enter the world)
LoopAsync(10000, function()
    ExecuteInGameThread(function()
        local pending = registerGameHooks()
        if pending == 0 then log("all game hooks registered") end
    end)
    for _, h in ipairs(GAME_HOOKS) do
        local s = gameHookStats[h[1]]
        if s == nil or not s.ok then return false end
    end
    return true
end)

---------------------------------------------------------------------------
-- Sniffer
---------------------------------------------------------------------------
local SNIFF_WORDS = { "damage", "onhit", "hitreact", "gethit", "takehit", "receivehit", "hurt", "attack",
    "strike", "parry", "block", "stagger", "spell", "cast", "magic", "abilityactivat", "activateability",
    "weaponart", "vampir", "ritual", "death", "ondie", "killed", "instakill", "finisher", "execution",
    "cinematic", "cutscene", "questcompleted", "questupdated", "levelup", "transform", "impact" }
local SNIFF_SKIP_PREFIX = { "get", "is", "can", "has", "should", "find", "set", "calc", "compute",
    "receivetick", "tick", "init", "construct", "destruct", "debug", "test", "print", "log", "update" }
local SNIFF_SKIP_PATH = { "/script/engine", "/script/umg", "/script/slate", "/script/coreuobject",
    "/script/niagara", "/script/animgraph", "/script/movierender", "/script/editor", "/script/commonui",
    "/script/aimodule", "/script/navigationsystem", "/script/chaos", "/script/physicscore",
    "/script/gameplaytags", "/script/metasound", "/script/audio", "/script/landscape", "/script/pcg" }

local sniffStats = {}   -- path -> { n, player, other, lastSelf }
local sniffOrder = {}

-- only the game's own code; never animation / UI / audio (anim code runs on worker threads -> crash)
local SNIFF_ONLY_PATH = { "/script/dogwood", "/script/dawnwalker", "/script/rebel", "/game/" }
local SNIFF_SKIP_ANY = { "anim", "locomotion", "widget", "wbp_", "/ui/", "tooltip", "audio", "sound",
    "akcomponent", "wwise", "material", "niagara", "fx_", "editor", "debug", "cheat", "test" }

-- returns 0 = no, 1 = list only, 2 = hook
local function sniffWanted(path)
    local lp = string.lower(path)
    local inGame = false
    for _, s in ipairs(SNIFF_ONLY_PATH) do if lp:sub(1, #s) == s then inGame = true break end end
    if not inGame then return 0 end
    for _, s in ipairs(SNIFF_SKIP_ANY) do if lp:find(s, 1, true) then return 0 end end
    local fname = lp:match(":([^:]+)$") or lp
    for _, s in ipairs(SNIFF_SKIP_PREFIX) do if fname:sub(1, #s) == s then return 1 end end
    for _, w in ipairs(SNIFF_WORDS) do if fname:find(w, 1, true) then return 2 end end
    return 0
end

local function ownerIsPlayer(obj, pawn)
    if pawn == nil or obj == nil then return false end
    if sameObj(obj, pawn) then return true end
    local ok, r = pcall(function()
        local o = obj:GetOuter()
        for _ = 1, 3 do
            if o == nil or not o:IsValid() then return false end
            if o:GetAddress() == pawn:GetAddress() then return true end
            o = o:GetOuter()
        end
        return false
    end)
    return ok and r
end

local function writeSniffReport()
    local f = io.open(DIR .. "sniff.log", "w")
    if not f then return end
    f:write(string.format("# DawnwalkerHaptics sniff report %s  (%d functions hooked)\n", os.date("%H:%M:%S"), #sniffOrder))
    f:write("# calls\tplayer\tother\tfunction\tlast self class\n")
    local rows = {}
    for _, p in ipairs(sniffOrder) do
        local s = sniffStats[p]
        if s.n > 0 then rows[#rows + 1] = { p, s } end
    end
    table.sort(rows, function(a, b) return a[2].n > b[2].n end)
    for _, r in ipairs(rows) do
        f:write(string.format("%d\t%d\t%d\t%s\t%s\n", r[2].n, r[2].player, r[2].other, r[1], r[2].lastSelf or ""))
    end
    f:close()
end

local cachedPawn, pawnAt, reportAt = nil, 0, 0

local function sniffCallback(path)
    return function(self)
        local s = sniffStats[path]
        s.n = s.n + 1
        local t = os.time()
        if t - pawnAt >= 2 then cachedPawn = playerPawn(); pawnAt = t end
        local obj = getParam(self)
        if ownerIsPlayer(obj, cachedPawn) then s.player = s.player + 1 else s.other = s.other + 1 end
        if s.n <= 3 then
            local okc, c = pcall(function() return obj:GetClass():GetFName():ToString() end)
            s.lastSelf = okc and c or "?"
        end
        if t - reportAt >= 15 then reportAt = t; writeSniffReport() end
    end
end

local function runSniffScan(reason)
    local t0 = os.clock()
    local candidates = {}
    local scanned, functions = 0, 0
    local gameFuncs = {}
    local ok, err = pcall(function()
        local funcClass = StaticFindObject("/Script/CoreUObject.Function")
        if funcClass == nil or not funcClass:IsValid() then error("UFunction class not found") end
        local function consider(obj)
            scanned = scanned + 1
            local okf, isF = pcall(function() return obj:IsA(funcClass) end)
            if not (okf and isF) then return end
            functions = functions + 1
            local okn, full = pcall(function() return obj:GetFullName() end)
            if okn and full then
                local path = full:gsub("^%S+%s+", "")
                local lp = string.lower(path)
                if lp:find("/script/dogwood", 1, true) or lp:find("/script/dawnwalker", 1, true) then
                    gameFuncs[#gameFuncs + 1] = path
                end
                if sniffStats[path] == nil and sniffWanted(path) == 2 then candidates[#candidates + 1] = path end
            end
        end
        ForEachUObject(function(obj) consider(obj) end)
    end)
    log(string.format("sniffer scanned %d objects, %d functions", scanned, functions))
    -- full list of the game's native functions, for offline reading
    table.sort(gameFuncs)
    local lf = io.open(DIR .. "functions_" .. reason:gsub("%W", "") .. ".log", "w")
    if lf then lf:write(table.concat(gameFuncs, "\n"), "\n"); lf:close() end
    -- hook combat-module functions first
    table.sort(candidates, function(a, b)
        local ca = a:lower():find("combat", 1, true) and 0 or 1
        local cb = b:lower():find("combat", 1, true) and 0 or 1
        if ca ~= cb then return ca < cb end
        return a < b
    end)
    if not ok then log("sniffer scan failed: " .. tostring(err)); return end
    local hookedN = 0
    for _, path in ipairs(candidates) do
        if #sniffOrder >= SNIFF_MAX_HOOKS then break end
        sniffStats[path] = { n = 0, player = 0, other = 0 }
        if pcall(RegisterHook, path, sniffCallback(path)) then
            hookedN = hookedN + 1
            sniffOrder[#sniffOrder + 1] = path
        else
            sniffStats[path] = false   -- remember failure, don't retry
        end
    end
    local f = io.open(DISC_FILE, "a")
    if f then
        f:write(string.format("---- sniffer (%s): %d new candidates, %d hooked, %d total, scan %.1fs ----\n",
            reason, #candidates, hookedN, #sniffOrder, os.clock() - t0))
        f:close()
    end
    log(string.format("sniffer (%s) hooked %d new functions, %d total", reason, hookedN, #sniffOrder))
    writeSniffReport()
end

if SNIFF then
    -- first scan once the player character exists (combat blueprints are loaded then), plus 20 s
    local fired = false
    LoopAsync(5000, function()
        if fired then return true end
        local okp, pawn = pcall(playerPawn)
        if okp and pawn then
            fired = true
            ExecuteWithDelay(SNIFF_DELAY_MS + 5000, function()
                ExecuteInGameThread(function() runSniffScan("auto") end)
            end)
            ExecuteWithDelay(SNIFF_DELAY_MS + 150000, function()   -- again later, for blueprints loaded in the world
                ExecuteInGameThread(function() runSniffScan("auto+2.5min") end)
            end)
            return true
        end
        return false
    end)
    pcall(function()
        RegisterKeyBind(Key.F6, function() ExecuteInGameThread(function() runSniffScan("F6") end) end)
    end)
end

---------------------------------------------------------------------------
-- Keys: F8 = test all four effects, F7 = write hook status to discovery.log
---------------------------------------------------------------------------
pcall(function()
    RegisterKeyBind(Key.F8, function()
        log("test pulses")
        ExecuteWithDelay(0, function() emit("dealt", 1) end)
        ExecuteWithDelay(700, function() emit("taken", 1) end)
        ExecuteWithDelay(1400, function() emit("spell", 1) end)
        ExecuteWithDelay(2300, function() emit("event", 1) end)
    end)
    RegisterKeyBind(Key.F7, function()
        local f = io.open(DISC_FILE, "a")
        if f then f:write("---- hooks ----\n" .. table.concat(hooked, "\n") .. "\n"); f:close() end
    end)
end)

do
    local f = io.open(DISC_FILE, "a")
    if f then
        f:write(string.format("==== DawnwalkerHaptics %s started %s ====\n%s\n", VERSION, os.date("%Y-%m-%d %H:%M:%S"), table.concat(hooked, "\n")))
        f:close()
    end
end
log("loaded, writing to " .. OUT_FILE)
