-- name: Kingdom Reclaimed (WIP)
-- description: Co-op campaign progression + revive system + classes + castle sieges. (Work in progress)

------------------------
-- kingdom reclaimed v1
------------------------

KR_DEBUG = true
local function kr_dprint(...)
    if KR_DEBUG then print("[KR]", ...) end
end

KR_FPS = 30

KR_TUNE = {
    -- Ghost / revive
    GHOST_SECONDS = 30,
    REVIVE_INVULN_SECONDS = 1.5,

    REVIVE_RADIUS = 450,
    REVIVE_HOLD_SECONDS = 1.0,
    REVIVE_MIN_HEALTH = 0x300,   -- >= 2 wedges
    REVIVE_COST = 0x100,         -- -1 wedge
    REVIVE_HEALTH = 0x200,       -- 1 wedge

    -- Downed camera (BIG zoom)
    DOWNED_CAM_FOCUS_DISTANCE = 3800, -- BIG zoom-out
    DOWNED_CAM_LERP = 0.28,          -- faster response

    -- Enemy multiplier
    ENEMY_MULTIPLIER = 3,
    ENEMY_CLONE_OFFSET = 140,

    -- Mini-toad summon
    MINI_TOAD_LIFETIME_SECONDS = 60,
    MINI_TOAD_SCALE = 0.45,
    MINI_TOAD_FOLLOW_SPEED = 7.5,
    MINI_TOAD_FOLLOW_DIST = 160,
}

local function kr_seconds_to_frames(seconds)
    return math.floor((seconds or 0) * KR_FPS + 0.5)
end

KR = { seconds_to_frames = kr_seconds_to_frames }

print("Kingdom Reclaimed loaded")
kr_dprint("Debug enabled")
if djui_chat_message_create ~= nil then
    djui_chat_message_create("\\#00FF00\\Kingdom Reclaimed loaded")
end

------------------------------------------------------------
-- Safe helpers (no errors)
------------------------------------------------------------

local function kr_try_set_obj_field(obj, key, val)
    if obj == nil then return false end
    if obj[key] == nil then return false end
    local ok = pcall(function() obj[key] = val end)
    return ok
end

local function kr_safe_set_mario_action(m, action, arg)
    if set_mario_action == nil then return false end
    if type(action) ~= "number" then return false end
    return pcall(set_mario_action, m, action, arg or 0)
end

local function kr_safe_set_mario_animation(m, anim)
    if set_mario_animation == nil then return false end
    if type(anim) ~= "number" then return false end
    return pcall(set_mario_animation, m, anim)
end

local function kr_get_yaw(m)
    -- faceAngle is Vec3s; use .y (not [1])
    if m.faceAngle ~= nil and m.faceAngle.y ~= nil then
        return m.faceAngle.y
    end
    return 0
end

------------------------------------------------------------
-- Player sync table state
------------------------------------------------------------

local function kr_ps(playerIndex)
    local s = gPlayerSyncTable[playerIndex]
    if s.kr_isGhost == nil then
        s.kr_isGhost = false
        s.kr_ghostTimer = 0
        s.kr_ghostExpired = false
        s.kr_reviveSeq = 0
    end
    return s
end

------------------------------------------------------------
-- DOWNED / GHOST SYSTEM
------------------------------------------------------------

local KR_FULL_HEALTH = 0x880

local function kr_clear_ghost_visuals(m)
    if (m.marioBodyState.modelState & MODEL_STATE_NOISE_ALPHA) ~= 0 then
        m.marioBodyState.modelState = m.marioBodyState.modelState & ~MODEL_STATE_NOISE_ALPHA
    end
    if m.marioObj ~= nil and m.marioObj.oOpacity ~= 255 then
        m.marioObj.oOpacity = 255
    end
end

local function kr_set_ghost_visuals(m)
    m.marioBodyState.modelState = m.marioBodyState.modelState | MODEL_STATE_NOISE_ALPHA
    if m.marioObj ~= nil then
        m.marioObj.oOpacity = 160
    end
end

local function kr_enter_ghost(m)
    local s = kr_ps(m.playerIndex)
    if s.kr_isGhost then return end

    s.kr_isGhost = true
    s.kr_ghostExpired = false
    s.kr_ghostTimer = kr_seconds_to_frames(KR_TUNE.GHOST_SECONDS)

    m.health = KR_FULL_HEALTH
    m.hurtCounter = 0
    m.healCounter = 0

    if type(ACT_START_CRAWLING) == "number" then
        kr_safe_set_mario_action(m, ACT_START_CRAWLING, 0)
    end

    if djui_chat_message_create then
        djui_chat_message_create("\\#FF4444\\Downed! You have 30 seconds to be revived.")
    end
end

local function kr_on_death(localMario)
    kr_enter_ghost(localMario)
    return false
end
hook_event(HOOK_ON_DEATH, kr_on_death)

local function kr_before_mario_update(m)
    if m.playerIndex ~= 0 then return end

    local s = kr_ps(0)
    if not s.kr_isGhost then return end

    -- Block jump/attack, keep camera controls intact
    local c = m.controller
    c.buttonPressed  = c.buttonPressed  & ~(A_BUTTON | B_BUTTON)
    c.buttonReleased = c.buttonReleased & ~(A_BUTTON | B_BUTTON)
    c.buttonDown = (c.buttonDown | Z_TRIG) & ~(A_BUTTON | B_BUTTON)

    -- Keep crawling
    if (m.action & ACT_FLAG_SWIMMING) ~= 0 then
        if type(ACT_WATER_IDLE) == "number" then
            kr_safe_set_mario_action(m, ACT_WATER_IDLE, 0)
        end
    elseif (m.action & ACT_FLAG_AIR) == 0 then
        -- IMPORTANT: don't spam ACT_START_CRAWLING every frame, or crawl never becomes movable.
        if type(ACT_CRAWLING) == "number" then
            if m.action ~= ACT_CRAWLING
                and (type(ACT_START_CRAWLING) ~= "number" or m.action ~= ACT_START_CRAWLING)
                and (type(ACT_STOP_CRAWLING) ~= "number" or m.action ~= ACT_STOP_CRAWLING)
            then
                kr_safe_set_mario_action(m, ACT_CRAWLING, 0)
            end
        end
    end
end
hook_event(HOOK_BEFORE_MARIO_UPDATE, kr_before_mario_update)

local function kr_mario_update(m)
    local s = kr_ps(m.playerIndex)

    if not s.kr_isGhost then
        kr_clear_ghost_visuals(m)
        return
    end

    kr_set_ghost_visuals(m)

    -- Only local player ticks their own timer & stays alive
    if m.playerIndex ~= 0 then return end

    m.health = KR_FULL_HEALTH
    m.invincTimer = 2
    m.hurtCounter = 0
    m.healCounter = 0

    if s.kr_ghostTimer > 0 then
        s.kr_ghostTimer = s.kr_ghostTimer - 1
    end

    if s.kr_ghostTimer <= 0 and not s.kr_ghostExpired then
        s.kr_ghostExpired = true
        if djui_chat_message_create then
            djui_chat_message_create("\\#FF0000\\Ghost timer expired! Mission Failed.")
        end
    end
end
hook_event(HOOK_MARIO_UPDATE, kr_mario_update)

local function kr_server_fail_check()
    if not network_is_server() then return end

    for i = 0, (MAX_PLAYERS - 1) do
        local np = gNetworkPlayers[i]
        if np ~= nil and np.connected then
            local s = kr_ps(i)
            if s.kr_ghostExpired then
                -- Clear for everyone, then restart
                for j = 0, (MAX_PLAYERS - 1) do
                    local np2 = gNetworkPlayers[j]
                    if np2 ~= nil and np2.connected then
                        local sj = kr_ps(j)
                        sj.kr_isGhost = false
                        sj.kr_ghostTimer = 0
                        sj.kr_ghostExpired = false
                    end
                end
                warp_restart_level()
                return
            end
        end
    end
end
hook_event(HOOK_UPDATE, kr_server_fail_check)

local function kr_allow_interact(m, obj, interactType)
    if kr_ps(m.playerIndex).kr_isGhost then return false end
    return true
end
hook_event(HOOK_ALLOW_INTERACT, kr_allow_interact)

------------------------------------------------------------
-- TOUCH REVIVE (Heart transfer)
------------------------------------------------------------

local KR_REVIVE_HOLD_FRAMES = kr_seconds_to_frames(KR_TUNE.REVIVE_HOLD_SECONDS)
local kr_reviveCharge = 0
local kr_reviveTarget = nil
local kr_revivePromptTarget = nil

local function kr_find_nearest_ghost_in_range(localMario)
    local bestIndex = nil
    local bestDist = 999999

    local localNp = gNetworkPlayers[0]
    if localNp == nil then return nil end

    for i = 1, (MAX_PLAYERS - 1) do
        local np = gNetworkPlayers[i]
        if np ~= nil and np.connected and np.currPositionValid then
            if np.currLevelNum == localNp.currLevelNum and np.currAreaIndex == localNp.currAreaIndex then
                if kr_ps(i).kr_isGhost then
                    local dist = vec3f_hdist(localMario.pos, gMarioStates[i].pos)
                    if dist < KR_TUNE.REVIVE_RADIUS and dist < bestDist then
                        bestDist = dist
                        bestIndex = i
                    end
                end
            end
        end
    end

    return bestIndex, bestDist
end

local function kr_do_revive(reviverMario, targetIndex)
    local targetSync = kr_ps(targetIndex)
    if not targetSync.kr_isGhost then return end

    if reviverMario.health < KR_TUNE.REVIVE_MIN_HEALTH then
        if djui_chat_message_create then
            djui_chat_message_create("\\#FFAAAA\\Need at least 2 wedges to revive!")
        end
        return
    end

    reviverMario.health = math.max(0x100, reviverMario.health - KR_TUNE.REVIVE_COST)

    targetSync.kr_isGhost = false
    targetSync.kr_ghostTimer = 0
    targetSync.kr_ghostExpired = false
    targetSync.kr_reviveSeq = targetSync.kr_reviveSeq + 1

    if djui_chat_message_create then
        local name = (gNetworkPlayers[targetIndex] and gNetworkPlayers[targetIndex].name) or "Teammate"
        djui_chat_message_create("\\#80FF80\\Revived " .. name .. "!")
    end
end

local function kr_revive_update(m)
    if m.playerIndex ~= 0 then return end

    if kr_ps(0).kr_isGhost then
        kr_reviveCharge = 0
        kr_reviveTarget = nil
        kr_revivePromptTarget = nil
        return
    end

    local targetIndex = kr_find_nearest_ghost_in_range(m)
    if not targetIndex then
        kr_reviveCharge = 0
        kr_reviveTarget = nil
        kr_revivePromptTarget = nil
        return
    end

    if kr_revivePromptTarget ~= targetIndex then
        kr_revivePromptTarget = targetIndex
        if djui_chat_message_create then
            djui_chat_message_create("\\#AAAAFF\\Hold \\#FFFF00\\Z\\#AAAAFF\\ to revive (costs 1 wedge).")
        end
    end

    local holdingZ = (m.controller.buttonDown & Z_TRIG) ~= 0
    if not holdingZ then
        kr_reviveCharge = 0
        kr_reviveTarget = nil
        return
    end

    if kr_reviveTarget ~= targetIndex then
        kr_reviveTarget = targetIndex
        kr_reviveCharge = 0
    end

    kr_reviveCharge = kr_reviveCharge + 1
    if kr_reviveCharge >= KR_REVIVE_HOLD_FRAMES then
        kr_reviveCharge = 0
        kr_do_revive(m, targetIndex)
    end
end
hook_event(HOOK_MARIO_UPDATE, kr_revive_update)

local kr_lastReviveSeq = nil

local function kr_apply_revive_effects(m)
    if m.playerIndex ~= 0 then return end

    local s = kr_ps(0)
    if kr_lastReviveSeq == nil then
        kr_lastReviveSeq = s.kr_reviveSeq
        return
    end
    if s.kr_reviveSeq == kr_lastReviveSeq then return end
    kr_lastReviveSeq = s.kr_reviveSeq

    kr_clear_ghost_visuals(m)

    m.health = KR_TUNE.REVIVE_HEALTH
    m.hurtCounter = 0
    m.healCounter = 0
    m.invincTimer = kr_seconds_to_frames(KR_TUNE.REVIVE_INVULN_SECONDS)

    if type(ACT_IDLE) == "number" then
        kr_safe_set_mario_action(m, ACT_IDLE, 0)
    end

    if djui_chat_message_create then
        djui_chat_message_create("\\#80FF80\\You were revived!")
    end
end
hook_event(HOOK_MARIO_UPDATE, kr_apply_revive_effects)

------------------------------------------------------------
-- DOWNED CAMERA (works reliably)
-- Strategy:
--  1) Set gLakituState.focusDistance huge while downed
--  2) Also boost romhack zoom-out dist/height if those functions exist
------------------------------------------------------------

local KR_CAM_DEFAULT_FOCUS = nil
local KR_CAM_ROM_DEFAULT = { outDist = nil, outHeight = nil }
local KR_CAM_ROM_APPLIED = false

local function kr_camera_update()
    if gLakituState == nil then return end

    -- Defaults once
    if KR_CAM_DEFAULT_FOCUS == nil then
        KR_CAM_DEFAULT_FOCUS = gLakituState.focusDistance or 800
    end
    if KR_CAM_ROM_DEFAULT.outDist == nil and camera_romhack_get_zoomed_out_dist ~= nil then
        KR_CAM_ROM_DEFAULT.outDist = camera_romhack_get_zoomed_out_dist()
    end
    if KR_CAM_ROM_DEFAULT.outHeight == nil and camera_romhack_get_zoomed_out_height ~= nil then
        KR_CAM_ROM_DEFAULT.outHeight = camera_romhack_get_zoomed_out_height()
    end

    local downed = kr_ps(0).kr_isGhost
    local target = downed and KR_TUNE.DOWNED_CAM_FOCUS_DISTANCE or KR_CAM_DEFAULT_FOCUS

    -- Smooth focusDistance
    local cur = gLakituState.focusDistance or KR_CAM_DEFAULT_FOCUS
    gLakituState.focusDistance = cur + (target - cur) * KR_TUNE.DOWNED_CAM_LERP

    -- Optional: romhack zoom settings (applied only while downed)
    if downed then
        if camera_romhack_set_zoomed_out_dist ~= nil then
            camera_romhack_set_zoomed_out_dist(KR_TUNE.DOWNED_CAM_FOCUS_DISTANCE)
        end
        if camera_romhack_set_zoomed_out_height ~= nil then
            camera_romhack_set_zoomed_out_height(950)
        end
        KR_CAM_ROM_APPLIED = true
    else
        if KR_CAM_ROM_APPLIED then
            if camera_romhack_set_zoomed_out_dist ~= nil and KR_CAM_ROM_DEFAULT.outDist ~= nil then
                camera_romhack_set_zoomed_out_dist(KR_CAM_ROM_DEFAULT.outDist)
            end
            if camera_romhack_set_zoomed_out_height ~= nil and KR_CAM_ROM_DEFAULT.outHeight ~= nil then
                camera_romhack_set_zoomed_out_height(KR_CAM_ROM_DEFAULT.outHeight)
            end
            KR_CAM_ROM_APPLIED = false
        end
    end
end
hook_event(HOOK_UPDATE, kr_camera_update)

------------------------------------------------------------
-- ENEMY MULTIPLIER (x3) - host/server only
------------------------------------------------------------

local KR_ENEMY_PROCESSED = {}
local function kr_obj_key(o)
    if o == nil then return nil end
    if o.oSyncID ~= nil and o.oSyncID ~= 0 then
        return "sid:" .. tostring(o.oSyncID)
    end
    return tostring(o)
end

local KR_ENEMY_SET = {}
local function kr_add_enemy_bhv(id)
    if type(id) == "number" then KR_ENEMY_SET[id] = true end
end

-- Common enemy behavior ids (only added if they exist in this build)
kr_add_enemy_bhv(id_bhvGoomba)
kr_add_enemy_bhv(id_bhvBobomb)
kr_add_enemy_bhv(id_bhvFlyGuy)
kr_add_enemy_bhv(id_bhvKoopa)

local function kr_is_triple_enemy(o)
    if o == nil or o.behavior == nil then return false end
    if get_id_from_behavior == nil then return false end
    local ok, bhvId = pcall(get_id_from_behavior, o.behavior)
    if not ok or type(bhvId) ~= "number" then return false end
    return KR_ENEMY_SET[bhvId] == true, bhvId
end

local function kr_on_object_load(o)
    if not network_is_server() then return end
    if KR_TUNE.ENEMY_MULTIPLIER <= 1 then return end

    local key = kr_obj_key(o)
    if key == nil then return end
    if KR_ENEMY_PROCESSED[key] then return end

    local isEnemy, bhvId = kr_is_triple_enemy(o)
    if not isEnemy then return end

    -- Mark original as processed so it doesn't re-clone
    KR_ENEMY_PROCESSED[key] = true

    if spawn_sync_object == nil or obj_get_model_id_extended == nil then return end
    local modelId = obj_get_model_id_extended(o)
    if type(modelId) ~= "number" then return end

    local offs = KR_TUNE.ENEMY_CLONE_OFFSET
    local positions = {
        { o.oPosX + offs, o.oPosY, o.oPosZ },
        { o.oPosX - offs, o.oPosY, o.oPosZ + offs },
    }

    for k = 1, (KR_TUNE.ENEMY_MULTIPLIER - 1) do
        local p = positions[((k - 1) % #positions) + 1]
        local clone = spawn_sync_object(bhvId, modelId, p[1], p[2], p[3], function(obj)
            -- prevent invis
            obj.oOpacity = 255
        end)
        if clone ~= nil then
            KR_ENEMY_PROCESSED[kr_obj_key(clone)] = true
        end
    end
end
hook_event(HOOK_ON_OBJECT_LOAD, kr_on_object_load)


------------------------------------------------------------
-- MINI TOAD SUMMON (AI v2: follow + attack + dramatic expire)
------------------------------------------------------------

-- Tuning (safe defaults if not set)
KR_TUNE.MINI_TOAD_AGGRO_RADIUS = KR_TUNE.MINI_TOAD_AGGRO_RADIUS or 1100
KR_TUNE.MINI_TOAD_ATTACK_RADIUS = KR_TUNE.MINI_TOAD_ATTACK_RADIUS or 180
KR_TUNE.MINI_TOAD_ATTACK_COOLDOWN_FRAMES = KR_TUNE.MINI_TOAD_ATTACK_COOLDOWN_FRAMES or 18
KR_TUNE.MINI_TOAD_CHASE_SPEED = KR_TUNE.MINI_TOAD_CHASE_SPEED or 28
KR_TUNE.MINI_TOAD_FOLLOW_SPEED = KR_TUNE.MINI_TOAD_FOLLOW_SPEED or 18
KR_TUNE.MINI_TOAD_TELEPORT_DIST = KR_TUNE.MINI_TOAD_TELEPORT_DIST or 2600
KR_TUNE.MINI_TOAD_DEATH_FRAMES = KR_TUNE.MINI_TOAD_DEATH_FRAMES or 55
KR_TUNE.MINI_TOAD_HP = KR_TUNE.MINI_TOAD_HP or 3

local KR_TOAD_STATE_IDLE   = 0
local KR_TOAD_STATE_WALK   = 1
local KR_TOAD_STATE_ATTACK = 2
local KR_TOAD_STATE_DYING  = 3

-- Compute once (never 0)
local KR_MINI_TOAD_LIFE_FRAMES = kr_seconds_to_frames(KR_TUNE.MINI_TOAD_LIFETIME_SECONDS or 60)
if type(KR_MINI_TOAD_LIFE_FRAMES) ~= "number" or KR_MINI_TOAD_LIFE_FRAMES < 60 then
    KR_MINI_TOAD_LIFE_FRAMES = 60 * KR_FPS
end

-- Enemy targets (only include ones that exist)
local KR_TOAD_TARGET_BHV_IDS = {}
local function kr_add_enemy_target(id)
    if type(id) == "number" then table.insert(KR_TOAD_TARGET_BHV_IDS, id) end
end
kr_add_enemy_target(id_bhvGoomba)
kr_add_enemy_target(id_bhvKoopa)
kr_add_enemy_target(id_bhvBobomb)
kr_add_enemy_target(id_bhvFlyGuy)

local function kr_dist2d(ax, az, bx, bz)
    local dx = ax - bx
    local dz = az - bz
    return math.sqrt(dx*dx + dz*dz)
end

local function kr_find_nearest_enemy(o, maxDist)
    if obj_get_nearest_object_with_behavior_id == nil then return nil, nil end

    local best = nil
    local bestDist = maxDist

    for i = 1, #KR_TOAD_TARGET_BHV_IDS do
        local bhvId = KR_TOAD_TARGET_BHV_IDS[i]
        local cand = obj_get_nearest_object_with_behavior_id(o, bhvId)
        if cand ~= nil then
            -- Optional check
            if obj_is_attackable == nil or obj_is_attackable(cand) then
                local d = kr_dist2d(o.oPosX, o.oPosZ, cand.oPosX, cand.oPosZ)
                if d < bestDist then
                    best = cand
                    bestDist = d
                end
            end
        end
    end

    return best, bestDist
end

local function kr_apply_attack_flags(enemy)
    if enemy == nil or enemy.oInteractStatus == nil then return end

    local flags = 0
    if type(ATTACK_PUNCH) == "number" then flags = flags | ATTACK_PUNCH end
    if type(INT_STATUS_WAS_ATTACKED) == "number" then flags = flags | INT_STATUS_WAS_ATTACKED end
    if type(INT_STATUS_INTERACTED) == "number" then flags = flags | INT_STATUS_INTERACTED end

    enemy.oInteractStatus = (enemy.oInteractStatus or 0) | flags
end

-- Best-effort animation. Many models map 0/1/2 as idle/walk/attack.
local function kr_toad_anim(o, state)
    if cur_obj_init_animation_and_extend_if_at_end == nil then return end
    local idx = 0
    if state == KR_TOAD_STATE_WALK then idx = 1 end
    if state == KR_TOAD_STATE_ATTACK then idx = 2 end
    pcall(cur_obj_init_animation_and_extend_if_at_end, idx)
end

local id_bhvMiniToadKR = nil

local function bhv_mini_toad_init(o)
    -- Detach from any parent / prevent “stuck to Mario”
    o.parentObj = nil
    o.oParentRelativePosX = 0
    o.oParentRelativePosY = 0
    o.oParentRelativePosZ = 0

    o.oFlags = OBJ_FLAG_UPDATE_GFX_POS_AND_ANGLE
    o.oOpacity = 255
    o.oInteractType = 0
    o.oIntangibleTimer = 0

    o.oHealth = KR_TUNE.MINI_TOAD_HP

    -- Use oHomeX as spawn frame (we control it)
    local now = (gGlobalTimer ~= nil and gGlobalTimer) or 0
    if o.oHomeX ~= nil then o.oHomeX = now end          -- spawn frame
    if o.oHomeY ~= nil then o.oHomeY = -1 end           -- death start frame
    if o.oAction ~= nil then o.oAction = KR_TOAD_STATE_WALK end
    if o.oAnimState ~= nil then o.oAnimState = KR_TOAD_STATE_WALK end

    -- Attack cooldown stored in oAngleVelRoll
    o.oAngleVelRoll = 0

    o.oDrawingDistance = 9000
    o.oGravity = 3.0
    o.oFriction = 0.85
    o.oBounciness = 0

    if obj_scale ~= nil then
        obj_scale(o, KR_TUNE.MINI_TOAD_SCALE)
    end

    -- Sync object normally (no fancy field list to avoid build differences)
    if network_init_object ~= nil then
        pcall(network_init_object, o, true, nil)
    end

    if obj_set_hitbox_radius_and_height ~= nil then
        obj_set_hitbox_radius_and_height(o, 45, 60)
    end
    if obj_set_hurtbox_radius_and_height ~= nil then
        obj_set_hurtbox_radius_and_height(o, 40, 55)
    end
end

local function bhv_mini_toad_loop(o)
    -- Owner global index stored in oBehParams2ndByte
    local ownerGlobal = o.oBehParams2ndByte
    if ownerGlobal == nil then
        if network_is_server() then obj_mark_for_deletion(o) end
        return
    end

    if network_local_index_from_global == nil then
        -- single-player fallback
        ownerGlobal = 0
    end

    local ownerLocal = (network_local_index_from_global ~= nil and network_local_index_from_global(ownerGlobal)) or 0
    local np = gNetworkPlayers[ownerLocal]
    if np == nil or not np.connected then
        if network_is_server() then obj_mark_for_deletion(o) end
        return
    end

    local m = gMarioStates[ownerLocal]
    if m == nil then
        if network_is_server() then obj_mark_for_deletion(o) end
        return
    end

    -- Use gGlobalTimer for lifetime (stable). Fall back to o.oTimer.
    local now = (gGlobalTimer ~= nil and gGlobalTimer) or (o.oTimer or 0)
    local spawnFrame = (o.oHomeX ~= nil and o.oHomeX) or now
    local age = now - spawnFrame

    -- DYING state for all (visual), server deletes after animation
    if (o.oAnimState == KR_TOAD_STATE_DYING) or (o.oAction == KR_TOAD_STATE_DYING) then
        local deathStart = (o.oHomeY ~= nil and o.oHomeY) or now
        local t = now - deathStart
        if t < 0 then t = 0 end

        -- Dramatic death: spin + float + fade + shrink + sparkles
        o.oFaceAngleYaw = (o.oFaceAngleYaw or 0) + 0x900
        o.oPosY = o.oPosY + 1.4
        o.oOpacity = math.max(0, 255 - t * 8)
        o.oActiveParticleFlags = (o.oActiveParticleFlags or 0) | (type(ACTIVE_PARTICLE_SPARKLES) == "number" and ACTIVE_PARTICLE_SPARKLES or 0)

        if obj_scale ~= nil then
            local pct = math.max(0, 1.0 - (t / KR_TUNE.MINI_TOAD_DEATH_FRAMES))
            obj_scale(o, KR_TUNE.MINI_TOAD_SCALE * pct)
        end

        if t == 0 then
            if cur_obj_play_sound_2 ~= nil and type(SOUND_OBJ_DYING_ENEMY1) == "number" then
                cur_obj_play_sound_2(SOUND_OBJ_DYING_ENEMY1)
            end
            if spawn_mist_particles_variable ~= nil then
                spawn_mist_particles_variable(35, 0, 2.4)
            elseif spawn_mist_particles ~= nil then
                spawn_mist_particles()
            end
        end

        if network_is_server() and t >= KR_TUNE.MINI_TOAD_DEATH_FRAMES then
            obj_mark_for_deletion(o)
        end
        return
    end

    -- Server decides when to start death (prevents “instant fly-away”)
    if network_is_server() and age >= KR_MINI_TOAD_LIFE_FRAMES then
        if o.oAnimState ~= nil then o.oAnimState = KR_TOAD_STATE_DYING end
        if o.oAction ~= nil then o.oAction = KR_TOAD_STATE_DYING end
        if o.oHomeY ~= nil then o.oHomeY = now end
        return
    end

    -- Clients: don't simulate AI; just play animation based on oAnimState
    if not network_is_server() then
        if o.oAnimState == KR_TOAD_STATE_ATTACK then
            kr_toad_anim(o, KR_TOAD_STATE_ATTACK)
        elseif o.oAnimState == KR_TOAD_STATE_WALK then
            kr_toad_anim(o, KR_TOAD_STATE_WALK)
        else
            kr_toad_anim(o, KR_TOAD_STATE_IDLE)
        end
        return
    end

    -- Server AI below
    if (o.oAngleVelRoll or 0) > 0 then
        o.oAngleVelRoll = o.oAngleVelRoll - 1
    end

    -- Formation slot around owner
    local sid = (o.oSyncID or 1)
    local slot = sid % 8
    local ang = slot * (0x10000 / 8)
    local rad = KR_TUNE.MINI_TOAD_FOLLOW_DIST
    local ox = sins(ang) * rad
    local oz = coss(ang) * rad

    local homeX = m.pos.x + ox
    local homeZ = m.pos.z + oz
    local distOwner = kr_dist2d(o.oPosX, o.oPosZ, homeX, homeZ)

    -- Teleport if far
    if distOwner > KR_TUNE.MINI_TOAD_TELEPORT_DIST then
        o.oPosX = homeX
        o.oPosY = m.pos.y
        o.oPosZ = homeZ
        o.oVelX = 0; o.oVelY = 0; o.oVelZ = 0
    end

    -- Target enemy
    local enemy, distE = kr_find_nearest_enemy(o, KR_TUNE.MINI_TOAD_AGGRO_RADIUS)

    if enemy ~= nil and distE ~= nil then
        local yaw = atan2s(enemy.oPosZ - o.oPosZ, enemy.oPosX - o.oPosX)
        o.oMoveAngleYaw = yaw
        o.oFaceAngleYaw = yaw

        -- Chase
        o.oVelY = 0
        o.oVelX = sins(yaw) * KR_TUNE.MINI_TOAD_CHASE_SPEED
        o.oVelZ = coss(yaw) * KR_TUNE.MINI_TOAD_CHASE_SPEED

        -- Attack
        if distE <= KR_TUNE.MINI_TOAD_ATTACK_RADIUS and (o.oAngleVelRoll or 0) <= 0 then
            o.oAnimState = KR_TOAD_STATE_ATTACK
            kr_toad_anim(o, KR_TOAD_STATE_ATTACK)
            o.oVelY = 16
            kr_apply_attack_flags(enemy)
            o.oAngleVelRoll = KR_TUNE.MINI_TOAD_ATTACK_COOLDOWN_FRAMES

            if cur_obj_play_sound_2 ~= nil and type(SOUND_OBJ_GOOMBA_ALERT) == "number" then
                cur_obj_play_sound_2(SOUND_OBJ_GOOMBA_ALERT)
            end
        else
            o.oAnimState = KR_TOAD_STATE_WALK
            kr_toad_anim(o, KR_TOAD_STATE_WALK)
        end
    else
        -- Follow owner formation
        local yaw = atan2s(homeZ - o.oPosZ, homeX - o.oPosX)
        o.oMoveAngleYaw = yaw
        o.oFaceAngleYaw = yaw

        local speed = KR_TUNE.MINI_TOAD_FOLLOW_SPEED
        o.oVelY = 0
        o.oVelX = sins(yaw) * speed
        o.oVelZ = coss(yaw) * speed

        if distOwner < 90 then
            o.oVelX = 0
            o.oVelZ = 0
            o.oAnimState = KR_TOAD_STATE_IDLE
            kr_toad_anim(o, KR_TOAD_STATE_IDLE)
        else
            o.oAnimState = KR_TOAD_STATE_WALK
            kr_toad_anim(o, KR_TOAD_STATE_WALK)
        end
    end

    if cur_obj_move_using_vel_and_gravity ~= nil then
        cur_obj_move_using_vel_and_gravity()
    elseif cur_obj_move_using_vel ~= nil then
        cur_obj_move_using_vel()
    end
end

id_bhvMiniToadKR = hook_behavior(nil, OBJ_LIST_DEFAULT, true, bhv_mini_toad_init, bhv_mini_toad_loop, "bhvMiniToadKR")

local function kr_spawn_mini_toad(count)
    if spawn_sync_object == nil or id_bhvMiniToadKR == nil then return end
    if type(E_MODEL_TOAD) ~= "number" then return end
    if not network_is_server() then
        if djui_chat_message_create then djui_chat_message_create("\\#FFAAAA\\Host only: spawning mini-toads.") end
        return
    end

    local ownerGlobal = (gNetworkPlayers[0] and gNetworkPlayers[0].globalIndex) or 0
    local m = gMarioStates[0]
    local n = math.max(1, math.min(10, count or 1))

    for i = 1, n do
        spawn_sync_object(id_bhvMiniToadKR, E_MODEL_TOAD, m.pos.x + i * 55, m.pos.y, m.pos.z, function(o)
            o.oBehParams2ndByte = ownerGlobal
            o.oOpacity = 255
        end)
    end

    if djui_chat_message_create then
        djui_chat_message_create("\\#80FF80\\Summoned mini-toads: " .. tostring(n))
    end
end


------------------------------------------------------------
-- DEBUG COMMANDS
------------------------------------------------------------

local function kr_cmd(msg)
    msg = (msg or ""):lower()

    if msg == "down" then
        kr_enter_ghost(gMarioStates[0])
        return true
    elseif msg == "revive" then
        local s = kr_ps(0)
        s.kr_isGhost = false
        s.kr_ghostTimer = 0
        s.kr_ghostExpired = false
        s.kr_reviveSeq = s.kr_reviveSeq + 1
        return true
    elseif msg == "hp2" then
        gMarioStates[0].health = 0x300
        return true
    elseif msg == "hp8" then
        gMarioStates[0].health = 0x880
        return true
    end

    -- /kr toad 3
    if msg:sub(1,4) == "toad" then
        local n = tonumber(msg:match("toad%s+(%d+)"))
        kr_spawn_mini_toad(n or 1)
        return true
    end

    if djui_chat_message_create then
        djui_chat_message_create("Usage: /kr down | /kr revive | /kr hp2 | /kr hp8 | /kr toad [1-10]")
    end
    return true
end
hook_chat_command("kr", "Kingdom Reclaimed debug: down/revive/hp/toad", kr_cmd)

------------------------------------------------------------
-- ACROBAT MOVEMENT (kept stable + wall climb)
------------------------------------------------------------

local air_jumps_used = 0
local is_wall_climbing = false
local sprintTapTimer = 0
local wasStickFwd = false
local isSprinting = false

local function acrobat_update(m)
    if m.playerIndex ~= 0 then return end
    if kr_ps(0).kr_isGhost then return end

    ---------------------------------------------------
    -- Sprint (double tap forward)
    ---------------------------------------------------
    local stick_fwd = (m.controller.stickY > 40.0)
    if stick_fwd and not wasStickFwd then
        if sprintTapTimer > 0 and sprintTapTimer < 15 then
            isSprinting = true
        else
            sprintTapTimer = 1
        end
    end
    if sprintTapTimer > 0 then
        sprintTapTimer = sprintTapTimer + 1
        if sprintTapTimer > 15 then sprintTapTimer = 0 end
    end
    if not stick_fwd or (m.action & ACT_FLAG_AIR) ~= 0 then
        isSprinting = false
    end
    if isSprinting and (m.action == ACT_WALKING or m.action == ACT_DECELERATING) then
        m.forwardVel = 65.0
        m.particleFlags = m.particleFlags | PARTICLE_DUST
    end
    wasStickFwd = stick_fwd

    ---------------------------------------------------
    -- Reset on ground
    ---------------------------------------------------
    if (m.action & ACT_FLAG_AIR) == 0 or m.action == ACT_WATER_JUMP then
        air_jumps_used = 0
        if is_wall_climbing then
            is_wall_climbing = false
            kr_try_set_obj_field(m.marioObj, "oFaceAnglePitch", 0)
            kr_try_set_obj_field(m.marioObj, "oMoveAnglePitch", 0)
            kr_try_set_obj_field(m.marioObj, "oFaceAngleRoll", 0)
            kr_try_set_obj_field(m.marioObj, "oMoveAngleRoll", 0)
        end
    end

    ---------------------------------------------------
    -- Air hops (up to 2 extra = “triple”)
    ---------------------------------------------------
    if (m.action & ACT_FLAG_AIR) ~= 0 and not is_wall_climbing and m.wall == nil then
        if (m.controller.buttonPressed & A_BUTTON) ~= 0 and m.actionTimer > 6 then
            if air_jumps_used < 2 then
                air_jumps_used = air_jumps_used + 1
                m.vel.y = math.max(m.vel.y, 0) + 40.0
                if type(ACT_TWIRLING) == "number" then
                    kr_safe_set_mario_action(m, ACT_TWIRLING, 0)
                end
            end
        end
    end

    ---------------------------------------------------
---------------------------------------------------
-- WALL CLIMB (pole animation version)
---------------------------------------------------
if (m.action & ACT_FLAG_AIR) ~= 0 and m.wall ~= nil then
    is_wall_climbing = true

    -- Use wall slide action to prevent gravity falling
    if type(ACT_WALL_SLIDE) == "number" then
        kr_safe_set_mario_action(m, ACT_WALL_SLIDE, 0)
    end

    -- Use pole climbing animation (looks MUCH better than crawl)
    if type(MARIO_ANIM_CLIMBING_POLE) == "number" then
        kr_safe_set_mario_animation(m, MARIO_ANIM_CLIMBING_POLE)
    end

    -- Rotate Mario 90° toward wall (safe pitch only)
    kr_try_set_obj_field(m.marioObj, "oFaceAnglePitch", -0x4000)
    kr_try_set_obj_field(m.marioObj, "oMoveAnglePitch", -0x4000)

    m.forwardVel = 0
    m.particleFlags = m.particleFlags | PARTICLE_SPARKLES

    ------------------------------------------------
    -- Vertical movement (stickY)
    ------------------------------------------------
    if m.controller.stickY > 20.0 then
        m.vel.y = 22.0
    elseif m.controller.stickY < -20.0 then
        m.vel.y = -22.0
    else
        m.vel.y = 0
    end

    ------------------------------------------------
    -- Horizontal shimmy (stickX)
    ------------------------------------------------
    local strafe = m.controller.stickX / 64.0
    if math.abs(strafe) > 0.15 then
        local speed = 16.0 * strafe
        if m.wall.normal ~= nil then
            local tx = -m.wall.normal.z
            local tz =  m.wall.normal.x
            m.vel.x = tx * speed
            m.vel.z = tz * speed

            -- small inward push to stay attached
            m.pos.x = m.pos.x - m.wall.normal.x * 2
            m.pos.z = m.pos.z - m.wall.normal.z * 2
        end
    else
        m.vel.x = 0
        m.vel.z = 0
    end

    ------------------------------------------------
    -- Jump off wall
    ------------------------------------------------
    if (m.controller.buttonPressed & A_BUTTON) ~= 0 then
        is_wall_climbing = false

        -- Reset rotation
        kr_try_set_obj_field(m.marioObj, "oFaceAnglePitch", 0)
        kr_try_set_obj_field(m.marioObj, "oMoveAnglePitch", 0)

        m.vel.y = 52.0

        if m.wall.normal ~= nil then
            m.vel.x = -m.wall.normal.x * 22
            m.vel.z = -m.wall.normal.z * 22
        end

        if type(ACT_JUMP) == "number" then
            kr_safe_set_mario_action(m, ACT_JUMP, 0)
        end
    end
else
    -- Left wall
    if is_wall_climbing then
        is_wall_climbing = false
        kr_try_set_obj_field(m.marioObj, "oFaceAnglePitch", 0)
        kr_try_set_obj_field(m.marioObj, "oMoveAnglePitch", 0)
    end
end
end
hook_event(HOOK_MARIO_UPDATE, acrobat_update)