-- We use a flat grid to track how much mist is in each cell, how fast it is
-- moving, and how far it has carried the cloud pattern. fog.script steps the
-- grid at 30 Hz and sends the result to the shader as a texture.
local M = { size = 64, step = 1 / 30, max_speed = 12 }

local min, max, floor, ceil = math.min, math.max, math.floor, math.ceil
local SIZE, DT, MAX_SPEED = M.size, M.step, M.max_speed
local LAST = SIZE - 1
local REST_DENSITY, MAX_DENSITY = 1, 2
local FADE_CURVE = 64
local LOG_FADE_CURVE = math.log(FADE_CURVE)
local MAX_OFFSET = 7                 -- Accumulated travel per axis, in texels
local VELOCITY_LEAD = 0.175          -- Extra travel at MAX_SPEED
local MAX_TRAVEL = MAX_OFFSET + VELOCITY_LEAD  -- Also decoded in fog.fp
local VELOCITY_DECAY = math.exp(-1.05 * DT)
local OFFSET_DECAY = math.exp(-0.43 * DT)
local DIFFUSION = 0.000625           -- Account for the larger cells
local DENSITY_TRANSPORT = 0.24       -- The cleared channel refills more slowly than the wisps move
local WIND_X, WIND_Z = 14, -13        -- Grid cells per unit of shader drift, along the broad banks

-- Distances below are in texels. The capped step distance determines how
-- much mist a walking character can move in one simulation tick.
local WALK = {
    min_step = 0.0175, max_step = 0.75, edge_margin = 2.5,
    -- Keep at least a few cells under the brush so it works between cell centers.
    radius = 3, bank_distance = 2.05,
    transfer_per_texel = 2.08, max_transfer = 0.94,
    forward_push = 5, sideways_push = 17,
}

local EDDY = {
    count = 16, spacing = 1.7, lifetime = 2.8,     -- Lifetime in seconds
    -- Eddies need to cover several coarse cells to survive smooth filtering.
    radius = 4, growth_per_second = 0.425, coupling = 0.4,
    behind_foot = 0.45, beside_foot = 2, forward_drift = 0.35,
    base_spin = 12, spin_per_step_texel = 11,
}

-- R/G encode signed travel around 128. Blue encodes visible density from clear to rest.
local SIGNED_ZERO, SIGNED_RANGE = 128, 127
local BYTE_MAX = 255

---@class FogEddy
---@field x number Center along grid X, in texels.
---@field z number Center along grid Z, in texels.
---@field dx number Drift along X, in texels per second.
---@field dz number Drift along Z, in texels per second.
---@field spin number Signed tangential speed scale.
---@field life number Seconds remaining. Zero marks an unused slot.

---We store the grid one row at a time. Grid coordinates start at (0, 0),
---and that first cell is at Lua index 1. A cell at (x, z) is at 1 + z * SIZE + x.
---@class FogField
---@field x number[] X velocities in texels per second.
---@field z number[] Z velocities in texels per second.
---@field d number[] Density, from 0 (clear) through 1 (rest) to 2 (compressed).
---@field offset_x number[] Accumulated X displacement of the cloud pattern, in texels.
---@field offset_z number[] Accumulated Z displacement of the cloud pattern, in texels.
---@field next_x number[] Scratch destination for transported X velocity.
---@field next_z number[] Scratch destination for transported Z velocity.
---@field next_d number[] Transported density before diffusion.
---@field next_offset_x number[] Scratch destination for transported X displacement.
---@field next_offset_z number[] Scratch destination for transported Z displacement.
---@field eddies FogEddy[] Reusable pool of rotating patches shed by walking.
---@field next_eddy integer Index of the next pool slot to reuse.
---@field stride number Travel accumulated toward the next eddy, in texels.
---@field side integer Side of the next eddy, alternating between 1 and -1.
---@field resting boolean True when the simulation can skip ticks and uploads.

local function clamp(value, low, high)
    return min(high, max(low, value))
end

-- Integer bounds of a brush on one axis. A brush outside the patch yields
-- an empty loop. Find the bounds once, before visiting any cells.
local function brush_span(center, radius)
    return max(0, ceil(center - radius)), min(LAST, floor(center + radius))
end

---Restore undisturbed mist. The next tick overwrites all scratch arrays.
---@param field FogField
function M.reset(field)
    field.resting = true
    field.stride, field.side, field.next_eddy = 0, 1, 1
    -- Allocate the pool on the first reset and reuse it thereafter.
    for i = 1, EDDY.count do
        local eddy = field.eddies[i] or { x = 0, z = 0, dx = 0, dz = 0, spin = 0, life = 0 }
        eddy.life = 0
        field.eddies[i] = eddy
    end
    for i = 1, SIZE * SIZE do
        field.x[i], field.z[i], field.d[i] = 0, 0, REST_DENSITY
        field.offset_x[i], field.offset_z[i] = 0, 0
    end
end

---Allocate a field and the storage its simulation ticks will reuse.
---@return FogField
function M.new()
    local field = {
        x = {}, z = {}, d = {}, offset_x = {}, offset_z = {},
        next_x = {}, next_z = {}, next_d = {}, next_offset_x = {}, next_offset_z = {},
        eddies = {},
    }
    ---@cast field FogField
    M.reset(field)
    return field
end

-- We let each eddy drift, spread out, and slow down. We gradually turn the
-- flow in nearby cells so the mist curls into the wake.
---@param field FogField
local function advance_eddies(field)
    for _, eddy in ipairs(field.eddies) do
        if eddy.life > 0 then
            eddy.life = max(0, eddy.life - DT)
            eddy.x = eddy.x + eddy.dx * DT
            eddy.z = eddy.z + eddy.dz * DT
            local radius = EDDY.radius + (EDDY.lifetime - eddy.life) * EDDY.growth_per_second
            local spin = eddy.spin * (eddy.life / EDDY.lifetime)
            local left, right = brush_span(eddy.x, radius)
            local top, bottom = brush_span(eddy.z, radius)
            for row = top, bottom do
                for col = left, right do
                    local u, v = (col - eddy.x) / radius, (row - eddy.z) / radius
                    local weight = max(0, 1 - u*u - v*v)^2 * EDDY.coupling
                    local i = 1 + row * SIZE + col
                    -- We turn the direction from the eddy's center by 90 degrees.
                    -- That pushes the mist around the center.
                    field.x[i] = field.x[i] + weight * (-v * spin - field.x[i])
                    field.z[i] = field.z[i] + weight * ( u * spin - field.z[i])
                end
            end
        end
    end
end

-- We move the mist by looking up where it came from. This is called advection.
-- We read the old grid and write to separate arrays so every cell sees the same tick.
---@param field FogField
local function advect(field, retention, refill, scroll_speed)
    local velocity_x, velocity_z = field.x, field.z
    local density, offset_x, offset_z = field.d, field.offset_x, field.offset_z
    local next_x, next_z, next_d = field.next_x, field.next_z, field.next_d
    local next_offset_x, next_offset_z = field.next_offset_x, field.next_offset_z
    local wind_step = scroll_speed * DT
    local wind_x, wind_z = WIND_X * wind_step, WIND_Z * wind_step
    for row = 0, LAST do
        for col = 0, LAST do
            local i = 1 + row * SIZE + col
            -- If the flow moves east, we look west for the mist that would arrive here.
            -- We account for local motion and wind, then blend the four cells around that spot.
            local source_x = clamp(col - velocity_x[i] * DT - wind_x, 0, LAST)
            local source_z = clamp(row - velocity_z[i] * DT - wind_z, 0, LAST)
            local ix, iz = floor(source_x), floor(source_z)
            local u, v = source_x - ix, source_z - iz
            local tl = 1 + iz * SIZE + ix
            local tr = 1 + iz * SIZE + min(LAST, ix + 1)
            local row_offset = min(1, LAST - iz) * SIZE
            local bl, br = tl + row_offset, tr + row_offset
            local wtl, wtr, wbl, wbr = (1-u)*(1-v), u*(1-v), (1-u)*v, u*v

            next_x[i] = VELOCITY_DECAY * (velocity_x[tl]*wtl + velocity_x[tr]*wtr + velocity_x[bl]*wbl + velocity_x[br]*wbr)
            next_z[i] = VELOCITY_DECAY * (velocity_z[tl]*wtl + velocity_z[tr]*wtr + velocity_z[bl]*wbl + velocity_z[br]*wbr)
            local transported = density[tl]*wtl + density[tr]*wtr + density[bl]*wbl + density[br]*wbr
            -- We only bring in part of the new density so the trail stays
            -- visible while wisps are already moving across it.
            transported = density[i] + DENSITY_TRANSPORT * (transported - density[i])
            -- We bring density back toward its resting value from either side.
            -- The clearing fills in, and banks with extra mist thin out.
            local delta = retention * (transported - REST_DENSITY)
            next_d[i] = REST_DENSITY + max(0, delta - refill) + min(0, delta + refill)

            -- We carry the old offset along with the flow and add this tick's
            -- local movement. We leave the overall wind scroll to the shader.
            -- Keeping some of the old offset lets a wisp stay curled as it slows down.
            local ox = offset_x[tl]*wtl + offset_x[tr]*wtr + offset_x[bl]*wbl + offset_x[br]*wbr + velocity_x[i] * DT
            local oz = offset_z[tl]*wtl + offset_z[tr]*wtr + offset_z[bl]*wbl + offset_z[br]*wbr + velocity_z[i] * DT
            next_offset_x[i] = clamp(ox * OFFSET_DECAY, -MAX_OFFSET, MAX_OFFSET)
            next_offset_z[i] = clamp(oz * OFFSET_DECAY, -MAX_OFFSET, MAX_OFFSET)
        end
    end
    -- We swap the arrays once we've finished reading the old grid.
    field.x, field.next_x = field.next_x, velocity_x
    field.z, field.next_z = field.next_z, velocity_z
    field.offset_x, field.next_offset_x = field.next_offset_x, field.offset_x
    field.offset_z, field.next_offset_z = field.next_offset_z, field.offset_z
end

---@param field FogField
local function diffuse_density(field)
    -- We blend in a little density from the four neighbours to soften the trail.
    -- At the patch edge we use the cell itself for any missing neighbour.
    local source = field.next_d
    for row = 0, LAST do
        local above, below = max(0, row-1)*SIZE, min(LAST, row+1)*SIZE
        local base = row * SIZE
        for col = 1, SIZE do
            local i = base + col
            local neighbours = source[above+col] + source[below+col]
                + source[base+max(1,col-1)] + source[base+min(SIZE,col+1)]
            field.d[i] = source[i] + DIFFUSION * (neighbours - 4 * source[i])
        end
    end
end

local function advance(field, retention, refill, scroll_speed)
    advance_eddies(field)
    advect(field, retention, refill, scroll_speed or 0)
    diffuse_density(field)
end

---Advance using the original exponential recovery rate, in inverse seconds.
function M.advance(field, recovery, scroll_speed)
    if field.resting then return end
    advance(field, math.exp(-max(0, recovery) * DT), 0, scroll_speed)
end

---We set how long a fully cleared cell takes to recover on its own.
---Mist flowing in from nearby cells can fill it sooner.
function M.advance_trail(field, fade_time, scroll_speed)
    if field.resting then return end
    -- We keep a fraction of the difference from normal density each tick,
    -- then trim a little more so the fade reaches normal density in finite time.
    local retention = fade_time > 0 and math.exp(-LOG_FADE_CURVE * DT / fade_time) or 0
    local refill = (1 - retention) / (FADE_CURVE - 1)
    advance(field, retention, refill, scroll_speed)
end

---@param field FogField
local function shed_eddy(field, x, z, forward_x, forward_z, force)
    -- We alternate sides so that successive eddies curl in opposite directions.
    local side = field.side
    field.side = -side
    -- We cycle through the slots so we can keep making eddies without creating new tables.
    local eddy = field.eddies[field.next_eddy]
    field.next_eddy = field.next_eddy % EDDY.count + 1
    eddy.x = x - forward_x * EDDY.behind_foot - side * forward_z * EDDY.beside_foot
    eddy.z = z - forward_z * EDDY.behind_foot + side * forward_x * EDDY.beside_foot
    eddy.dx = EDDY.forward_drift * forward_x - 0.5 * side * forward_z
    eddy.dz = EDDY.forward_drift * forward_z + 0.5 * side * forward_x
    eddy.spin = side * (EDDY.base_spin + EDDY.spin_per_step_texel * force)
    eddy.life = EDDY.lifetime
end

---We use a soft circle around the feet to push mist into banks along the path.
---As the player moves, these clearings overlap and leave a wake behind them.
---@param field FogField
---@param x number Current foot position along grid X, in texels.
---@param z number Current foot position along grid Z, in texels.
---@param dx number X displacement during this tick, in texels.
---@param dz number Z displacement during this tick, in texels.
function M.walk(field, x, z, dx, dz, leave_trail)
    local distance = math.sqrt(dx*dx + dz*dz)
    if distance < WALK.min_step then return end
    local margin = WALK.edge_margin
    if x < -margin or z < -margin or x > LAST+margin or z > LAST+margin then return end

    field.resting = false
    local forward_x, forward_z = dx/distance, dz/distance
    local force = min(distance, WALK.max_step)
    -- With trails disabled, we still push the flow so the wisps can curl.
    local transfer = leave_trail == false and 0 or min(WALK.max_transfer, force * WALK.transfer_per_texel)
    local left, right = brush_span(x, WALK.radius)
    local top, bottom = brush_span(z, WALK.radius)
    for row = top, bottom do
        for col = left, right do
            local rx, rz = col-x, row-z
            local weight = max(0, 1 - (rx*rx + rz*rz) / (WALK.radius * WALK.radius))^2
            local i = 1 + row * SIZE + col
            local moved = field.d[i] * transfer * weight
            -- We choose the bank on the same side of the path as this cell.
            local side = (rz*forward_x - rx*forward_z >= 0) and 1 or -1
            local bank_x = floor(col - side * forward_z * WALK.bank_distance + 0.5)
            local bank_z = floor(row + side * forward_x * WALK.bank_distance + 0.5)
            if bank_x >= 0 and bank_x < SIZE and bank_z >= 0 and bank_z < SIZE then
                local bank = 1 + bank_z * SIZE + bank_x
                field.d[bank] = min(MAX_DENSITY, field.d[bank] + moved)
            end
            -- We clear the full amount underfoot. Any excess that does not fit
            -- in the bank, or lands beyond the patch, leaves the grid.
            field.d[i] = field.d[i] - moved
            local push_x = WALK.forward_push * forward_x - WALK.sideways_push * side * forward_z
            local push_z = WALK.forward_push * forward_z + WALK.sideways_push * side * forward_x
            field.x[i] = clamp(field.x[i] + weight * force * push_x, -MAX_SPEED, MAX_SPEED)
            field.z[i] = clamp(field.z[i] + weight * force * push_z, -MAX_SPEED, MAX_SPEED)
        end
    end

    -- We leave a new eddy after moving far enough along the path.
    field.stride = field.stride + force
    if field.stride >= EDDY.spacing then
        field.stride = field.stride - EDDY.spacing
        shed_eddy(field, x, z, forward_x, forward_z, force)
    end
end

-- Fold the short velocity lead into the travel before rounding to one byte.
local function travel_byte(offset, velocity)
    local travel = offset + velocity * (VELOCITY_LEAD / MAX_SPEED)
    return floor(SIGNED_ZERO + 0.5 + clamp(travel / MAX_TRAVEL, -1, 1) * SIGNED_RANGE)
end

---Write one RGBA8 texel per cell: X/Z travel, density, opaque alpha.
---@param field FogField
---@param stream buffer_stream|number[] Writable simulation map.
function M.pack(field, stream)
    local neutral = true
    local sleep_speed = 0.5 * MAX_SPEED / SIGNED_RANGE
    for i = 1, SIZE * SIZE do
        local k = (i-1) * 4
        local vx, vz = field.x[i], field.z[i]
        local tx = travel_byte(field.offset_x[i], vx)
        local tz = travel_byte(field.offset_z[i], vz)
        local density = min(BYTE_MAX, floor(0.5 + BYTE_MAX * field.d[i]))
        stream[k+1], stream[k+2], stream[k+3], stream[k+4] = tx, tz, density, BYTE_MAX
        -- The offset and velocity can cancel in the packed texture. We check
        -- the underlying velocity too before letting the field go to sleep.
        neutral = neutral and tx == SIGNED_ZERO and tz == SIGNED_ZERO and math.abs(field.d[i] - REST_DENSITY) < 0.5 / BYTE_MAX
            and math.abs(vx) < sleep_speed and math.abs(vz) < sleep_speed
    end
    if not neutral then return end
    for _, eddy in ipairs(field.eddies) do
        if eddy.life > 0 then return end
    end
    field.resting = true
end

return M
