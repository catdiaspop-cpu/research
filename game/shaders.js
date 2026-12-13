// WebGPU shaders for the 3D engine.
// Kept deliberately simple and explicit: one forward-plus style path with a
// fixed-size point-light array, distance fog, and an emissive channel. No
// alpha/sorting --- everything renders opaque.

export const VERT = /* wgsl */ `
struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) uv: vec2<f32>,
};

struct Light {
    pos: vec4<f32>,      // xyz + intensity
    color: vec4<f32>,    // rgb + radius
};

struct Globals {
    view: mat4x4<f32>,
    proj: mat4x4<f32>,
    camera_pos: vec4<f32>,
    time: f32,
    light_count: u32,
    lights: array<Light, 8>,
};

struct MeshData {
    model: mat4x4<f32>,
    color: vec4<f32>,
    emissive: vec4<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) world_pos: vec3<f32>,
    @location(1) world_normal: vec3<f32>,
    @location(2) uv: vec2<f32>,
};

@group(0) @binding(0) var<uniform> globals: Globals;
@group(1) @binding(0) var<uniform> mesh: MeshData;

@vertex
fn vs_main(in: VertexInput) -> VertexOutput {
    let worldPos = mesh.model * vec4<f32>(in.position, 1.0);
    let worldNormal = (mesh.model * vec4<f32>(in.normal, 0.0)).xyz;
    var out: VertexOutput;
    out.position = globals.proj * globals.view * worldPos;
    out.world_pos = worldPos.xyz;
    out.world_normal = worldNormal;
    out.uv = in.uv;
    return out;
}
`;

export const FRAG = /* wgsl */ `
struct Light {
    pos: vec4<f32>,
    color: vec4<f32>,
};

struct Globals {
    view: mat4x4<f32>,
    proj: mat4x4<f32>,
    camera_pos: vec4<f32>,
    time: f32,
    light_count: u32,
    lights: array<Light, 8>,
};

struct MeshData {
    model: mat4x4<f32>,
    color: vec4<f32>,
    emissive: vec4<f32>,
};

struct FragmentInput {
    @location(0) world_pos: vec3<f32>,
    @location(1) world_normal: vec3<f32>,
    @location(2) uv: vec2<f32>,
};

@group(0) @binding(0) var<uniform> globals: Globals;
@group(1) @binding(0) var<uniform> mesh: MeshData;
@group(2) @binding(0) var albedoTex: texture_2d<f32>;
@group(2) @binding(1) var albedoSampler: sampler;

@fragment
fn fs_main(in: FragmentInput) -> @location(0) vec4<f32> {
    let N = normalize(in.world_normal);

    // gentle ambient hemisphere (cool + warm top/bottom)
    let ambient = vec3<f32>(0.045, 0.050, 0.062);
    let upMask = clamp(0.5 + 0.5 * N.y, 0.0, 1.0);
    var radiance = vec3<f32>(0.0);
    radiance += ambient * (0.6 + 0.4 * upMask);

    for (var i = 0u; i < 8u; i = i + 1u) {
        if (i < globals.light_count) {
            let lightPos = globals.lights[i].pos.xyz;
            let lightDir = lightPos - in.world_pos;
            let dist = length(lightDir) + 0.001;
            let ndl = max(dot(N, lightDir / dist), 0.0);
            let intensity = globals.lights[i].pos.w;
            let radius = max(globals.lights[i].color.w, 0.01);
            let atten = intensity / (1.0 + 0.25 * dist * dist);
            let edgeFade = smoothstep(0.0, 1.0, 1.0 - dist / radius);
            radiance += globals.lights[i].color.rgb * atten * ndl * edgeFade;
        }
    }

    // specular highlight: sharper, warmer — sells "shiny wet stone/glass"
    let viewDir = normalize(globals.camera_pos.xyz - in.world_pos);
    let spec = vec3<f32>(0.0);
    for (var i = 0u; i < 8u; i = i + 1u) {
        if (i < globals.light_count) {
            let lightPos = globals.lights[i].pos.xyz;
            let lightDir = lightPos - in.world_pos;
            let dist = length(lightDir) + 0.001;
            let halfDir = normalize(lightDir / dist + viewDir);
            let specPow = 32.0;
            let specLight = globals.lights[i].color.rgb * globals.lights[i].pos.w
                / (1.0 + 0.25 * dist * dist);
            spec += specLight * pow(max(dot(N, halfDir), 0.0), specPow);
        }
    }

    let tex = textureSample(albedoTex, albedoSampler, in.uv).rgb;
    let albedo = tex * mesh.color.rgb;
    var color = albedo * radiance + mesh.emissive.rgb * 1.5 + spec * 0.35;

    // distance fog toward a dark warm-gray
    let dist = length(globals.camera_pos.xyz - in.world_pos);
    let fog = smoothstep(6.0, 46.0, dist);
    let fogColor = vec3<f32>(0.012, 0.010, 0.009);
    color = mix(color, fogColor, clamp(fog, 0.0, 1.0));

    // filmic-ish tone mapping: keep highlights, crush shadows gently
    color = color / (1.0 + color);
    color = pow(color, vec3<f32>(0.82));

    return vec4<f32>(color, 1.0);
}
`;
