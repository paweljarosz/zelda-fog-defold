# Reactive ground fog in Defold - step by step guide

In this tutorial, I'll explain how this effect is made and you'll be able to draw ground fog on a quad and make it part around the player. The look is inspired by the 2026 remake of The Legend of Zelda: Ocarina of Time.

Once you understand the effect, you can adapt it e.g. for mud, snow, grass or any other surface that should show the character’s trail.

### Copy the project

Open a copy of this project or start from a [sample-third-person-playground](https://github.com/defold/sample-third-person-playground) from Defold (you can create it directly from Defold welocome screen, in samples), and add this fog project as dependency.

We’ll use its camera, player, and fog resources so you can focus on the effect only.

1. Open [fog.mesh](../fog/fog.mesh).
2. Set **Vertices** to `/fog/single_slice.buffer` - this is an example mesh with a single quad.
3. In [game.collection](../game/game.collection), expand **ground_fog**.
4. Select its **fog** script component.
5. Check that **Player** is `/player/character`.
6. Set **Swirl Strength** to `0`.
7. Keep **Wind Speed** at `1`.
8. In [fog.fp](../fog/fog.fp), find the last line of `main()`: `color = vec4(mistColor, alpha);`.
9. For steps 1-9, put the preview code after that line and before the closing brace of `main()`. Wrap it in `if (tint.a >= 0.0) { … }`. The fog script sends a nonnegative density in `tint.a`, so you can see the preview while the script keeps sending the regular shader inputs.
10. Replace the contents of the preview block at each step.
11. Use **Project → Build** after each tutorial step.

### 1. Draw on a quad

We start with a flat quad on the XZ plane. You draw anything on it, even a single color first, but I decided to draw a checkerboard first, so that it could be then re-used where we split the quad into smaller patches to blend them with a bigger patch of noise for more irregularity.
In the vertex shader, pass its X and Z coordinates to the fragment shader as texture coordinates, or **UVs**. On this quad, X and Z run from −0.5 to 0.5, so add 0.5 to get UVs from 0 to 1. The GPU fills in the values between the corners. We can now tell where any pixel sits on the quad. [Vertex shader](../fog/fog.vp)

For a quick check, multiply UV by 8 and round down with `floor()`. You now have the column and row of each square. You can use `mod(column + row, 2.0)` to alternate the color. When walking in game, the squares should stay on the quad in the same place.

For this first step, paste the whole preview block just before the closing brace of `main()`.

```glsl
if (tint.a >= 0.0) {
    vec2 square = floor(fieldUV * 8.0);
    float check = mod(square.x + square.y, 2.0);
    vec3 dark = vec3(0.10, 0.18, 0.24);
    vec3 light = vec3(0.20, 0.32, 0.39);
    color = vec4(mix(dark, light, check), 1.0);
}
```

![Blue checkerboard anchored to the fog quad](images/01-coordinates.jpg)

### 2. Draw a still texture

In [fog.mesh](../fog/fog.mesh), the first texture slot already points to [mist.png](../fog/mist.png). In the [material](../fog/fog.material), the shader uses that slot as `mist_noise`. Replace the code inside the preview block with the lines below. We copy green into all three output channels to get grayscale and set alpha to 1 for an opaque preview.

```glsl
float shade = texture(mist_noise, fieldUV).g;
color = vec4(vec3(shade), 1.0);
```

![A single channel of the noise texture drawn in grayscale](images/02-texture.jpg)

### 3. Move the texture

Keep step 2’s output and replace its `float shade` line with the two lines below. `driftTime` is already available in `main()`. The `mist_noise` sampler repeats on U and V, so the image should be wrapped at the edges. The gray pattern should move now.

In the game, we keep a running drift value. Each frame we add the distance the wind travels in that frame. With the ##Wind Speed** you can define how fast the texture is moving. [Drift update](../fog/fog.script)

```glsl
vec2 scrollingUV = fieldUV + vec2(-0.65, 0.25) * driftTime;
float shade = texture(mist_noise, scrollingUV).g;
```

![The texture shifts between two frames taken three seconds apart with the camera still](images/03-scrolling-texture.jpg)

### 4. Add soft noise

Imagine a grid where every corner gets a random shade of gray. If you use one shade for the whole square, you get blocks. Blend the shades at the four corners and you get soft patches. Add another grid with smaller squares and mix in just a little of it. Check out this clip that shows the blocks, the soft patches, and then the finer detail. [Making noise](footage/04-making-noise.mp4)

Add these helpers just above `main()` in `fog.fp`. Call the first helper to get a repeatable shade for each grid corner. Call the second to blend the four corner values based on your position in the square.

```glsl
float previewRandom(vec2 corner) {
    return fract(sin(dot(corner, vec2(127.1, 311.7))) * 43758.5453);
}

float previewNoise(vec2 point) {
    vec2 corner = floor(point);
    vec2 weight = smoothstep(vec2(0.0), vec2(1.0), fract(point));
    float bottom = mix(previewRandom(corner),
                       previewRandom(corner + vec2(1.0, 0.0)), weight.x);
    float top = mix(previewRandom(corner + vec2(0.0, 1.0)),
                    previewRandom(corner + vec2(1.0, 1.0)), weight.x);
    return mix(bottom, top, weight.y);
}
```

Replace the contents of the preview block with this. Build once with `shade = blocks`. Change it to `shade = soft` and build again. Finally, change it to `shade = mix(soft, fine, 0.27)` and build once more. Compare the three views with the image. You’ve just previewed value noise. In the next step, you’ll use the seamless texture included with the game.

```glsl
vec2 grid = fieldUV * 14.0;
float blocks = previewRandom(floor(grid));
float soft = previewNoise(grid);
float fine = previewNoise(grid * 2.1 + vec2(11.7));
float shade = blocks;
color = vec4(vec3(shade), 1.0);
```

![Random gray squares blend into soft patches, then gain finer detail](images/04-making-noise.jpg)

### 5. Mix clouds and wisps

We use the ready-made noise texture for both sizes of cloud. Take a slow, broad sample and a finer sample at a different angle. We'll give them different scroll directions to achieve an effect of these sliding across the larger clouds. Start by mixing the two shades in grayscale. Once that looks good, use brightness to decide how much cloud you see. [Noise samples in the fragment shader](../fog/fog.fp)

Remove the two helpers from step 4. In the preview block, use the result already computed by `main()`. We reuse the shipped texture here. With **Swirl Strength** still at 0, the wake cannot bend the cloud coordinates yet.

```glsl
color = vec4(vec3(noiseDensity), 1.0);
```

![Broad clouds with finer wisps moving across them](images/05-noise.jpg)

### 6. Clear a circle around the player

We'll now create a new map for detecting where the player is and drawing its "trail" in the mist. I call it a density map, as player clears the density of the fog, when walking in it. The density should slowly be mixed with the rest over time.

To achieve it, first we'll be passing player's position to the new map, and we'll clear a circle around that position.

The fog script already passes the feet position in the fog object’s local coordinates as `footprint.xy`. In the preview block, replace the grayscale clouds with the circle below. We measure from the player’s feet to the pixel we’re drawing. `step()` returns 0 inside the radius and 1 outside. Walk around and check that the dark circle stays under the player without leaving a trail.

```glsl
float outside = step(90.0, length(ground - footprint.xy));
vec3 clear = vec3(0.025, 0.055, 0.10);
vec3 rest = vec3(0.24, 0.37, 0.46);
color = vec4(mix(clear, rest, outside), 1.0);
```

With a 90-unit radius, you should easily see the debug circle. For the regular clearing, set **Clear Radius** instead.

![A dark circle clears the fog under the player without leaving a trail](images/06-player-circle.jpg)

### 7. Remember where the player walked

Now we'll draw the trail/path.

We'll lay a grid over the quad and give each cell an amount of mist. Each should be initialized with denisity = `1`. As the player moves, we'll stamp a soft circle into the grid, and keep those values for the next tick. When the stamps overlap, you'll see a continuous trail.

Try bringing every cell a little closer to 1 each tick to simulate disappearing of the trail over time. A cell might go from 1 to 0.2 when you pass, then climb back toward 1 while you stand somewhere else. In the demo, the simulation also trims a little of the remaining difference each tick so the fade can finish. With **Trail Fade Time**, you can set how long a fully cleared cell takes to fill on its own. Nearby mist can fill it sooner. [Trail update](../fog/field.lua)

For this preview, make the trail in [field.lua](../fog/field.lua) by replacing the two functions below in place. Keep the other functions and constants. Set **Trail Fade Time** on `ground_fog` to `4` for steps 7–9 so you can see the trail fade within a short run.

```lua
function M.advance_trail(field, fade_time, scroll_speed)
    if field.resting then return end
    local refill = min(1, DT / max(fade_time, DT))
    for row = 0, LAST do
        local base = row * SIZE
        for col = 0, LAST do
            local i = base + col + 1
            local incoming = field.d[i]
            field.next_d[i] = incoming + (REST_DENSITY - incoming) * refill
        end
    end
    field.d, field.next_d = field.next_d, field.d
end

function M.walk(field, x, z, dx, dz, leave_trail)
    if not leave_trail or dx*dx + dz*dz < WALK.min_step^2 then return end
    local left, right = brush_span(x, WALK.radius)
    local top, bottom = brush_span(z, WALK.radius)
    field.resting = false
    for row = top, bottom do
        for col = left, right do
            local distance_squared = (col-x)^2 + (row-z)^2
            local weight = max(0, 1 - distance_squared / WALK.radius^2)
            local i = 1 + row * SIZE + col
            field.d[i] = min(field.d[i], 1 - 0.94 * weight)
        end
    end
end
```

In `fog.fp`, replace the circle with a view of the grid. The script already puts the density in the blue channel of `flow_map`. Walk, turn and stop. The mark should stay where you walked and grow lighter.

```glsl
float previewDensity = texture(flow_map, fieldUV).b;
vec3 clear = vec3(0.025, 0.055, 0.10);
vec3 rest = vec3(0.24, 0.37, 0.46);
color = vec4(mix(clear, rest, previewDensity), 1.0);
```

![The curved trail stays in place and fades after the player stops](images/07-trail-with-memory.jpg)

### 8. Let the wind carry the trail

To simulate wind advection, let's say the wind moves mist one cell east every tick. To find what should be in cell 8 now, we look at what was in cell 7 last tick. With half a cell of movement, blend the cells on either side of the lookup point. With movement in both X and Z, blend the four cells around it.

Keep the previous grid available until you’ve finished reading from it. Write the moved values into separate storage so one cell can’t pick up a value you’ve already moved this tick. Try a steady breeze first. Even after you stop walking, the old stamps should slide across the ground. [Advection in Lua](../fog/field.lua)

Keep step 7’s brush and shader preview. In its temporary `M.advance_trail`, replace `local incoming = field.d[i]` with the two lines below. Look a quarter of a cell west by mixing the current cell with its west neighbour. At the west edge, use the current cell for both samples. The simulation then fades the transported value when it writes to `next_d`. At the end, swap the arrays so the simulation can read the new grid on the next tick.

```lua
local west = base + max(0, col - 1) + 1
local incoming = field.d[i] * 0.75 + field.d[west] * 0.25
```

The breeze only moves along X. The game traces along both axes and also includes the flow around the player.

![The wake drifts away from the stopped player as the wind carries it](images/08-advection.jpg)

### 9. Give the trail banks and curls

We want the effect to disappear and merge with the rest of the mist more naturally. When we clear mist underfoot, we move some of it into cells beside the path. In the simulation, those cells can hold more than 1. We also leave small rotating patches of flow, called **eddies**, as the player moves. They alternate sides and lose strength over time, so the curl can outlast the step that made it.

After moving the fog, blend a little density from nearby cells to soften the trail. This is **diffusion**. We also carry the density more slowly than the cloud pattern so the gap remains visible while wisps move across it. In the debug image, dark blue shows the cleared trail and gold shows mist that has collected at the sides. [Walking and diffusion](../fog/field.lua)

Restore your unchanged copy of `field.lua` to bring in the game’s walking brush, eddies, and diffusion. The normal texture stops at full density, so we temporarily divide by `MAX_DENSITY` to make the banks visible. In `M.pack`, replace the line that assigns `local density` with this one.

```lua
local density = min(BYTE_MAX, floor(0.5 + BYTE_MAX * field.d[i] / MAX_DENSITY))
```

Replace the contents of the shader preview block with this. At rest the blue channel is now about 0.5. Multiply by 2 to recover the range, then use gold for values above 1.

```glsl
float previewDensity = texture(flow_map, fieldUV).b * 2.0;
vec3 rest = vec3(0.24, 0.37, 0.46);
vec3 thin = mix(vec3(0.025, 0.055, 0.10), rest, min(previewDensity, 1.0));
vec3 gold = vec3(0.99, 0.78, 0.48);
color = vec4(mix(thin, gold, clamp(previewDensity - 1.0, 0.0, 1.0)), 1.0);
```

![Dark wake with pale gold banks on either side](images/09-density.jpg)

### 10. Use the map to thin the clouds

Go back to the cloud pattern from step 5. Read the density at the same spot and use it to decide how thick the mist should be. The shader squares the density before applying it. With a density of 0.5, you therefore see a quarter of the thickness, so the gap stands out. Fade near the edges of the quad so you can see past the patch without seeing its rectangular outline. [Thickness and edge fade](../fog/fog.fp)

Restore the original `M.pack` line by restoring your unchanged `field.lua` again. Remove the whole preview block from `fog.fp`, leaving `color = vec4(mistColor, alpha);` as the last line of `main()`. Set **Clear Radius** to `0` to isolate the stored trail. Keep **Swirl Strength** at `0` and keep the single quad. Build and walk through a cloud. You should see thinner fog along the trail while the cloud pattern drifts with the wind.

![A single fog layer with a thin path through the clouds and soft patch edges](images/10-shading-the-density.jpg)

### 11. Bend the wisps with the flow

Keep track of how far the cloud pattern has moved along X and Z. If the mist at a pixel travelled 30 units east, sample the cloud image 30 units west to get the part of the pattern that arrived there. The offset varies across the trail. That’s what turns a straight wisp into a curl.

Keep the soft clearing around the feet as a separate check each rendered frame. The grid runs at 30 Hz, but the clearing can follow the player between those ticks. We thin the upper mist a little less so some still passes in front of the character. [Shader](../fog/fog.fp) · [Player contact in Lua](../fog/fog.script)

Set **Swirl Strength** back to `1`. Set **Clear Radius** to `20`. Build with the single quad. Walk through a thick cloud. With the flow warp back on, you should see a curl where you turn. The soft clearing should follow the feet even while the rest of the trail lingers.

![One transparent fog layer with a visible wake](images/11-interaction.jpg)

### 12. Stack three thin layers

To achieve a bit more 3D-ish look I've added a few layers into one mesh, ordered from bottom to top for a camera looking down and all use the same effect. We'll read red from the noise texture for the low slice, green for the middle, and blue for the top. The channels have related shapes, so they look like parts of the same patch of mist. Assign each slice a share of the total thickness and convert that share into opacity. Where the slices overlap, you'll see a thicker bank.

Draw the solid scene first. Keep depth testing on for the fog so objects can hide mist behind them. Turn depth writes off so the transparent slices can blend with each other. [Slice geometry and weights](../fog/slices.buffer) · [Render pass](../render/custom.render_script)

![Three layers of mist blending around the character](images/12-layers.jpg)

Open [fog.mesh](../fog/fog.mesh). Set **Vertices** back to [slices.buffer](../fog/slices.buffer). Set **Trail Fade Time** back to `62` to match the demo. Build and compare the mist around the legs and the trail with step 11. The single quad sits at the middle height and gets the full thickness weight. The stack splits that weight across three heights. When you change the mesh, every instance of it uses the new setting. [Side-by-side clip](footage/compare-one-three-layers.mp4)

## How the grid reaches the shader?

The Lua simulation keeps density, velocity and travel in separate arrays. The shader only needs visible density and the distance to look back, so we pack one RGBA8 pixel per cell in a reusable texture.

| Channel | What we store |
| --- | --- |
| Red and green | Travel along X and Z. We add a small amount based on the current speed so the wisps respond as soon as the flow starts. |
| Blue | Visible density. A byte of 0 means clear and 255 means resting mist. Lua keeps density above 1 in banks, but the texture caps it at full visible density. |
| Alpha | 255 in every cell. The shader computes fog opacity from the clouds, density, clearing and edge fade. |

Byte 128 means zero travel. Values on either side represent travel in opposite directions. The shader reads the channels as numbers from 0 to 1, so it multiplies by 255, subtracts 128 and scales the result by `7.175 / 127.0` to get travel in grid cells. It then multiplies by the size of a cell to convert that travel to patch units. [Packing](../fog/field.lua) · [Decoding](../fog/fog.fp)

The cloud image goes in the first texture slot. The script binds the grid to the second slot, `texture1`. The shader reads travel and density together from the packed texture. The shader blends a 4 × 4 neighborhood with four linear texture reads, so tight bends look round even on a coarse grid. [Mesh and texture slots](../fog/fog.mesh) · [Sampler settings](../fog/fog.material)

### Simulation cost

A 64 × 64 grid has 4,096 cells. At four bytes per cell, each upload is 16 KiB. The script runs the simulation at 30 Hz and uploads once after any ticks it runs that frame. When the field returns to rest and the eddies expire, the shader can keep scrolling the clouds without new uploads.

When you widen the patch, each cell covers more ground. If you keep the same resolution, the wake will be wider and you will see less detail in it. Keep the walking brush and eddies wide enough to cover several cells so they still show up after filtering.

## Sources

### Inspiration

- [Nintendo’s release announcement](https://www.nintendo.com/us/whatsnew/its-time-experience-the-legend-of-zelda-ocarina-of-time-reborn-exclusively-for-nintendo-switch-2/)
- [Digitec’s hands-on preview](https://www.digitec.ch/en/page/the-legend-of-zelda-ocarina-of-time-preview-does-the-remake-of-the-n64-classic-convince-43987)
- [Technical review of the remake’s rendering](https://tubesum.app/v/the-legend-of-zelda-ocarina-of-time-performance-review)
- [Cheap Ground Fog, a CC0 Godot example](https://oddpotatodev.itch.io/godot-cheap-ground-fog)

### Defold references

- [Runtime textures and atlases](https://defold.com/manuals/atlas/)
- [Model texture slots](https://defold.com/manuals/model/)
- [Shaders](https://defold.com/manuals/shader/) and [materials](https://defold.com/manuals/material/)
- [Render pipeline](https://defold.com/manuals/render/)
- [Noise shader example](https://defold.com/examples/material/noise/)
- [Orbit camera example](https://defold.com/examples/render/orbit_camera/)
