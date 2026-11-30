#version 140

// We shade one pixel of one fog slice at a time.
in highp vec4 patch_coords;
in mediump vec2 layer;   // x = relative height, y = this slice's share of the fog
out vec4 color;

uniform sampler2D mist_noise; // Repeating cloud pattern: R = low, G = middle, B = high
uniform sampler2D flow_map;   // Simulation: RG = signed XZ travel, B = density
uniform fog_settings {
    vec4 tint;         // RGB = mist color, A = optical density multiplier
    vec4 footprint;    // XY = feet in XZ, ZW = short lead in the direction of travel
    vec4 body_contact; // Half-strength radius, floor clearing, calf clearing, proximity
    vec4 motion;       // Noise scale, accumulated drift, warp strength, unused
};

// Texture encoding. Keep these in sync with pack() in fog/field.lua.
#define BYTE_MAX                  255.0
#define SIGNED_ZERO_BYTE          128.0
#define SIGNED_BYTE_RANGE         127.0
#define MAX_TRAVEL_TEXELS         7.175

// A slow, broad distortion shapes the clouds and softens the grid lookup.
#define GRID_GRAIN_SCALE          0.15
#define GRID_JITTER_TEXELS        0.55
#define GRAIN_Y_SAMPLE_OFFSET     vec2(0.31, 0.0)
#define GRAIN_DRIFT               vec2(0.31, -0.23)

// Noise coordinates. Larger scales fit more repeats into the same area.
// The two rotations and drift directions keep the patterns from lining up.
#define MIDDLE_SLICE_HEIGHT       0.55
#define BANK_ROTATION             mat2(0.92, 0.392, -0.392, 0.92)
#define BANK_SCALE                0.29
#define BANK_DRIFT                vec2(-0.29, 0.11)
#define BANK_CURL_UV              0.045
#define WISP_ROTATION             mat2(0.68, -0.733, 0.733, 0.68)
#define WISP_SCALE                0.39
#define WISP_DRIFT                vec2(0.13, -0.20)
#define WISP_START_UV             vec2(0.37, 0.67)
#define WISP_WARP_FRACTION        0.58
#define BANK_WEIGHT               0.76  // The remaining weight goes to the wisps
#define CLOUD_LOWER_THRESHOLD     0.21
#define CLOUD_THRESHOLD_AT_HEIGHT 0.13  // Added to the lower threshold at the top
#define CLOUD_UPPER_THRESHOLD     0.88

// Body interaction.
#define FOOT_LEAD_FRACTION        0.60
#define CONTACT_WIDTH_MIN_SCALE   0.86
#define CONTACT_WIDTH_MAX_SCALE   1.14
#define UPPER_MIST_RETENTION      0.10

// Optical depth controls how much background light a slice blocks.
#define CLOUD_DEPTH               1.585
#define EDGE_FADE_START_UV        0.01
#define EDGE_FADE_END_UV          0.17
#define EDGE_IRREGULARITY_UV      0.08
#define UNDERSIDE_COLOR_SCALE     vec3(0.54, 0.67, 0.81)
#define BASE_LIGHT                0.08
#define HEIGHT_LIGHT              0.29
#define BILLOW_LIGHT              0.63

// We work out how much each of four neighbours should count along one axis.
// We pair them up so the texture's linear filter can blend each pair for us.
// This gives us two sample positions and a weight for mixing the two results.
vec3 cubicAxis(float f) {
    float left = 1.0 - f;
    float w0 = left * left * left / 6.0;
    float w3 = f * f * f / 6.0;
    float w1 = (4.0 - 6.0 * f * f + 3.0 * f * f * f) / 6.0;
    float leftPair = w0 + w1;
    float rightPair = 1.0 - leftPair;
    return vec3(-w0 / leftPair, 1.0 + w3 / rightPair, rightPair);
}

// We do that in both directions to read a 4 by 4 neighbourhood with four
// texture lookups. Blending the neighbours keeps the grid from showing through.
vec3 sampleFlow(vec2 uv, vec2 texelUV) {
    vec2 cell = uv / texelUV - 0.5;
    vec2 center = floor(cell) + 0.5;
    vec3 x = cubicAxis(fract(cell.x));
    vec3 y = cubicAxis(fract(cell.y));
    vec2 a = (center + vec2(x.x, y.x)) * texelUV;
    vec2 b = (center + vec2(x.y, y.y)) * texelUV;
    vec3 lower = mix(texture(flow_map, a).rgb, texture(flow_map, vec2(b.x, a.y)).rgb, x.z);
    vec3 upper = mix(texture(flow_map, vec2(a.x, b.y)).rgb, texture(flow_map, b).rgb, x.z);
    return mix(lower, upper, y.z);
}

void main() {
    // 1. We use UVs from 0 to 1 to find this pixel on the simulation grid.
    // Each texture pixel covers one grid cell. We also work out the position
    // relative to the center of the patch so the noise stays anchored to it.
    vec2 fieldUV = patch_coords.xy;
    vec2 ground = (fieldUV - 0.5) * patch_coords.zw;
    vec2 texelUV = 1.0 / vec2(textureSize(flow_map, 0));
    vec2 patchNoiseUV = ground * motion.x;
    float driftTime = motion.y;

    // We read two slow-moving values from the noise, one for X and one for Z.
    // We center them around zero so the lookup can move a little in either
    // direction. That breaks up the straight edges of the simulation grid.
    vec2 grainUV = patchNoiseUV * GRID_GRAIN_SCALE;
    vec2 grainScroll = GRAIN_DRIFT * driftTime;
    vec2 grain = vec2(texture(mist_noise, grainUV + grainScroll).r,
                      texture(mist_noise, grainUV + (GRAIN_Y_SAMPLE_OFFSET - grainScroll)).r) - 0.5;
    vec2 sampleUV = fieldUV + grain * GRID_JITTER_TEXELS * texelUV;

    // 2. We read how far the mist has moved along X and Z. The texture gives
    // us values between 0 and 1, so we scale back to bytes and subtract 128.
    // A byte of 128 means zero travel, with smaller and larger values on either side.
    vec3 flowSample = sampleFlow(sampleUV, texelUV);
    vec2 signedBytes = flowSample.rg * BYTE_MAX - SIGNED_ZERO_BYTE;
    vec2 travelTexels = signedBytes * (MAX_TRAVEL_TEXELS / SIGNED_BYTE_RANGE);

    // If a wisp moved right, we look left to find the part of the pattern that
    // arrived here. We convert the travel from cells to patch units before
    // subtracting it. Nearby pixels can move by different amounts, so the pattern bends.
    vec2 cellSize = texelUV * patch_coords.zw;
    vec2 transportedUV = (ground - travelTexels * cellSize * motion.z) * motion.x;

    // 3. We store a different noise pattern in each color channel. Red is
    // for the low slice, green is for the middle, and blue is for the top.
    // We blend between those patterns based on the height of this slice.
    float height = layer.x;
    float lowWeight = 1.0 - smoothstep(0.0, MIDDLE_SLICE_HEIGHT, height);
    float highWeight = smoothstep(MIDDLE_SLICE_HEIGHT, 1.0, height);
    vec3 sliceWeights = vec3(lowWeight, 1.0 - lowWeight - highWeight, highWeight);

    // We sample broad cloud shapes first. We scroll them with the wind and
    // use the slow noise from earlier to gently bend their outlines.
    vec2 bankUV = BANK_ROTATION * transportedUV * BANK_SCALE + BANK_DRIFT * driftTime;
    bankUV += grain * BANK_CURL_UV;
    float billow = dot(texture(mist_noise, bankUV).rgb, sliceWeights);

    // We sample the fine wisps at a different scale and angle, with their own
    // scroll direction. We bend them less so they still have detail when the
    // larger clouds stretch. We combine both samples to get the cloud shape.
    vec2 detailUV = mix(patchNoiseUV, transportedUV, WISP_WARP_FRACTION);
    vec2 wispUV = WISP_ROTATION * detailUV * WISP_SCALE;
    vec2 wispScroll = WISP_START_UV + WISP_DRIFT * driftTime;
    float wisps = dot(texture(mist_noise, wispUV + wispScroll).rgb, sliceWeights);
    float noiseDensity = BANK_WEIGHT * billow + (1.0 - BANK_WEIGHT) * wisps;
    float cloud = smoothstep(CLOUD_LOWER_THRESHOLD + CLOUD_THRESHOLD_AT_HEIGHT * height,
                             CLOUD_UPPER_THRESHOLD, noiseDensity);

    // 4. We thin the fog along a short line from the feet in the direction
    // of travel. We measure from the closest point on that line. When the
    // player stops, we measure from the feet and avoid dividing by zero.
    vec2 fromFeet = ground - footprint.xy;
    vec2 lead = footprint.zw * FOOT_LEAD_FRACTION;
    float alongStep = clamp(dot(fromFeet, lead) / max(1.0, dot(lead, lead)), 0.0, 1.0);
    vec2 fromStep = fromFeet - alongStep * lead;

    // We fade the clearing with distance so there is no hard circle around
    // the feet. At one radius it has half strength. We thin higher slices
    // less so some mist can still pass in front of the player.
    float radius = body_contact.x * mix(CONTACT_WIDTH_MIN_SCALE, CONTACT_WIDTH_MAX_SCALE, wisps);
    float contact = exp2(-dot(fromStep, fromStep) / (radius * radius)) * body_contact.w;
    float bodyMask = 1.0 - contact * mix(body_contact.y, body_contact.z, height);

    // 5. We use the map's blue channel to thin the cloud pattern where the
    // player left a wake. We keep a little more of the cloud in higher slices
    // near the player. Where the noise has no cloud, the result stays clear.
    float density = flowSample.b * flowSample.b;
    density = mix(density, 1.0, UPPER_MIST_RETENTION * height * contact);
    float opticalDepth = CLOUD_DEPTH * cloud * density * bodyMask;

    // 6. We fade the mist near the closest patch edge. We vary the fade with
    // the cloud pattern so the patch does not end in a straight line.
    vec2 edgeDistances = min(fieldUV, 1.0 - fieldUV);
    float edgeDistance = min(edgeDistances.x, edgeDistances.y) + (billow - 0.5) * EDGE_IRREGULARITY_UV;
    float feather = smoothstep(EDGE_FADE_START_UV, EDGE_FADE_END_UV, edgeDistance);

    // 7. We use a cooler tint near the floor and a brighter tint for the
    // tops of the clouds. We give each slice a share of the total thickness.
    // We turn that share into opacity by taking one minus the fraction of
    // light that gets through. The render pass uses this opacity to blend
    // the slices over the scene. Solid objects in front can hide the mist.
    vec3 underside = tint.rgb * UNDERSIDE_COLOR_SCALE;
    float brightness = BASE_LIGHT + HEIGHT_LIGHT * height + BILLOW_LIGHT * billow;
    vec3 mistColor = mix(underside, tint.rgb, brightness);
    float alpha = 1.0 - exp(-opticalDepth * tint.a * layer.y * feather);
    color = vec4(mistColor, alpha);
}
