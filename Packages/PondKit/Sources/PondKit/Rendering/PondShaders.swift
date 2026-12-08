// Metal 源码在运行时编译：不依赖 Xcode 的 metal 工具链，自定义主题以后也能带自己的着色器。
enum PondShaderSource {
    static let source = #"""
#include <metal_stdlib>
using namespace metal;

struct PondUniforms {
    float4 u0;        // viewW, viewH, time, refraction(pt)
    float4 tint;      // rgb, caustics
    float4 deep;      // rgb, causticScale(pt)
    float4 skyTop;    // rgb, specular
    float4 skyBottom; // rgb, edgeShadow
    float4 light;     // rgb, brightness
    float4 lightDir;  // xyz, breeze
    float4 bedXform;  // scale.xy, offset.xy
    float4 misc;      // simTexel.xy, energy, cellPt
    float4 extra;     // reflection, hasSky, fastField, night
    float4 coverRect; // 水底封面：中心 xy、半宽高 zw（点，已含沉降缩放）
    float4 coverA;    // alpha, 圆角(pt), 模糊(mip bias), lift(0 落定 … 1 刚入水)
    float4 coverB;    // 影子偏移 xy(pt), 提亮, 封面水波强度(0 稳 … 1 原样扭)
    float4 reflA;     // 水面倒影：封面中心 x, 封面中心在折痕上方多远, 边长, 纵向压扁
    float4 reflB;     // 不透明度(0 = 不画), 淡没距离(pt), 0, 0
    float4 beat;      // 音乐：beatGlow(0…1 人声/中高频 → 焦散亮纹亮度), 焦散时钟(随 beatGlow 流得快一点), 0, 0
    float4 capRect;   // 水底歌名：中心 xy、半宽高 zw（点，跟封面一起沉降缩放）
    float4 capA;      // alpha, 池底额外折射倍数(封面 = 1), 焦散吃多少(0…1), 0
    float4 look;      // 水面反光系数 surfaceGlare(1 = 原样；乘在天空倒影、菲涅尔、太阳高光上，也压焦散过曝), 鱼体质感(1 开), 0, 0
    float4 glass;     // 水底封面样式(1 = 玻璃方块, 0 = 瓷砖), 0, roll(rad，+ = 右边往下), pitch(rad，+ = 靠屏幕下沿那边往下)
};

struct SimDrop { float2 pos; float radius; float strength; };
struct SimParams { uint count; float damping; float2 pad; };

constexpr sampler linSampler(filter::linear, mip_filter::linear, address::clamp_to_edge);
constexpr sampler bedSampler(filter::linear, mip_filter::linear, address::mirrored_repeat);

// ---------------------------------------------------------------- 波动模拟（高度场）
kernel void pond_wave_step(texture2d<float, access::read> src [[texture(0)]],
                           texture2d<float, access::write> dst [[texture(1)]],
                           constant SimParams& p [[buffer(0)]],
                           constant SimDrop* drops [[buffer(1)]],
                           uint2 gid [[thread_position_in_grid]]) {
    uint w = dst.get_width(), h = dst.get_height();
    if (gid.x >= w || gid.y >= h) return;
    int2 g = int2(gid);
    int2 mx = int2(int(w) - 1, int(h) - 1);
    float2 c = src.read(gid).xy;
    float l = src.read(uint2(clamp(g + int2(-1, 0), int2(0), mx))).x;
    float r = src.read(uint2(clamp(g + int2( 1, 0), int2(0), mx))).x;
    float u = src.read(uint2(clamp(g + int2(0, -1), int2(0), mx))).x;
    float d = src.read(uint2(clamp(g + int2(0,  1), int2(0), mx))).x;
    float avg = (l + r + u + d) * 0.25;
    float vel = (c.y + (avg - c.x) * 2.0) * p.damping;
    float hgt = c.x + vel;
    for (uint i = 0; i < p.count; i++) {
        float dd = distance(float2(g), drops[i].pos);
        if (dd < drops[i].radius) {
            hgt += drops[i].strength * (cos(dd / drops[i].radius * M_PI_F) * 0.5 + 0.5);
        }
    }
    float2 e = min(float2(g), float2(mx) - float2(g));
    float edge = saturate(min(e.x, e.y) / 5.0);
    float k = mix(0.93, 1.0, edge);
    dst.write(float4(hgt * k * 0.9996, vel * k, 0, 1), gid);
}

// ---------------------------------------------------------------- 公共函数
struct FSOut { float4 pos [[position]]; float2 uv; };

vertex FSOut pond_fullscreen(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    FSOut o;
    o.pos = float4(p * 2.0 - 1.0, 0, 1);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

static float2 hash22(float2 p) {
    float3 p3 = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.xx + p3.yz) * p3.zy);
}

static float vnoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float2 w = f * f * (3.0 - 2.0 * f);
    float a = hash22(i).x, b = hash22(i + float2(1, 0)).x;
    float c = hash22(i + float2(0, 1)).x, d = hash22(i + float2(1, 1)).x;
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y) - 0.5;
}

// 微风：两层反向漂移的噪声（不是平面波，避免出现整齐的斜条纹高光）
static float breezeH(float2 p, float t, float amp) {
    amp *= 4.0;
    float2 q = p * 0.018;
    float h = vnoise(q + float2(t * 0.11, t * 0.05)) * 1.0
            + vnoise(q * 1.9 + float2(-t * 0.16, t * 0.12) + 7.3) * 0.55
            + vnoise(q * 3.7 + float2(t * 0.21, -t * 0.19) + 3.1) * 0.25
            + vnoise(q * 7.1 + float2(-t * 0.33, -t * 0.27) + 9.7) * 0.10;
    return amp * h;
}

static float surfH(texture2d<float> hm, float2 uv, constant PondUniforms& u) {
    float2 p = uv * u.u0.xy;
    return hm.sample(linSampler, uv).x + breezeH(p, u.u0.z, u.lightDir.w * (1.0 + u.misc.z * 2.5));
}

static float2 surfGrad(texture2d<float> hm, float2 uv, constant PondUniforms& u) {
    float e = max(1.5, u.misc.w);
    float2 du = float2(e / u.u0.x, 0), dv = float2(0, e / u.u0.y);
    float hx = surfH(hm, uv + du, u) - surfH(hm, uv - du, u);
    float hy = surfH(hm, uv + dv, u) - surfH(hm, uv - dv, u);
    return float2(hx, hy) / (2.0 * e);
}

static float voroEdge(float2 x, float t) {
    float2 n = floor(x), f = fract(x);
    float f1 = 8.0, f2 = 8.0;
    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            float2 gq = float2(float(i), float(j));
            float2 o = hash22(n + gq);
            o = 0.5 + 0.42 * sin(t * (0.6 + o.yx * 0.5) + 6.2831 * o);
            float d = length(gq + o - f);
            if (d < f1) { f2 = f1; f1 = d; } else if (d < f2) { f2 = d; }
        }
    }
    return f2 - f1;
}

// 焦散：两层 Voronoi 边网 + 扭曲，模拟水面把阳光聚成的亮网
static float causticField(float2 p, float t) {
    float2 w = p + 0.22 * float2(sin(p.y * 1.7 + t * 0.9), sin(p.x * 1.9 - t * 0.8));
    float a = voroEdge(w, t);
    float b = voroEdge(w * 1.61 + float2(3.1, 7.7), t * 1.3 + 2.0);
    float la = pow(saturate(1.0 - a / 0.17), 2.4);
    float lb = pow(saturate(1.0 - b / 0.21), 2.4);
    return la * 0.75 + lb * 0.45 + la * lb * 0.9;
}

// ---------------------------------------------------------------- 水面场预计算
// 每个模拟格算一次 水面坡度(gx,gy) + 曲率(lap)，池底和水面两个全屏 pass 直接采样这张小图，
// 不再每个像素各自算 32 次噪声。格子 4pt，像素量只有屏幕的 1/64，插值后肉眼看不出差别。
kernel void pond_field(texture2d<float, access::sample> hm [[texture(0)]],
                       texture2d<float, access::write> out [[texture(1)]],
                       constant PondUniforms& u [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    uint w = out.get_width(), h = out.get_height();
    if (gid.x >= w || gid.y >= h) return;
    float2 uv = (float2(gid) + 0.5) / float2(w, h);
    float2 g = surfGrad(hm, uv, u);
    float e = max(1.5, u.misc.w);
    float2 du = float2(e / u.u0.x, 0), dv = float2(0, e / u.u0.y);
    float h0 = hm.sample(linSampler, uv).x;
    float lap = (hm.sample(linSampler, uv + du).x + hm.sample(linSampler, uv - du).x
               + hm.sample(linSampler, uv + dv).x + hm.sample(linSampler, uv - dv).x - 4.0 * h0) / (e * e);
    out.write(float4(g, lap, 0), gid);
}


// ---------------------------------------------------------------- 水底封面
// 封面像一块方瓷砖躺在池底：跟池底一起吃焦散；按水面坡度 g 额外错位（波纹扭它）；
// 偏池水色、对比稍降、边缘一圈压暗；四周一圈接触暗影（沉降时影子离得远、更糊）。
// 只在封面附近才采样封面纹理，其余像素直接返回。
static float coverSD(float2 q, float2 b, float r) {
    float2 d = abs(q) - b + r;
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - r;
}

// ---------------------------------------------------------------- 水底封面 · 玻璃方块
// 封面印在一块有厚度的玻璃方块底面上，方块平躺在池底（可随手机倾斜转一个小角度）。全部实时算，不用贴图假装：
// 透视相机（眼睛在封面正上方偏屏幕下沿那侧）→ 每个像素一条视线 → 在方块局部坐标里对「圆角矩形挤出 + 倒角」
// 的距离场做步进求交 → 命中点法线 → 折射进玻璃打到底面取封面（倒角处折射偏得多 = 封面/池底被扭弯）、
// 菲涅尔亮边、顶面一条随光源和倾斜角走的条形高光、玻璃吸收（越厚越青绿）、底面焦散；方块底下压软阴影 + 聚光亮边。
// 倾斜只转这块玻璃：池底、鱼、水面都不动，也不改任何顶点。
static float glassBoxSD(float3 q, float2 hb, float R, float hz, float rb) {
    float d2 = coverSD(q.xy, hb - rb, max(R - rb, 0.0));
    float2 w = float2(d2, abs(q.z) - hz + rb);
    return min(max(w.x, w.y), 0.0) + length(max(w, 0.0)) - rb;
}

// 局部 → 世界：先绕 y 轴转 roll（+ = 右边往下），再绕 x 轴转 pitch（+ = 靠屏幕下沿那边往下）
static float3x3 glassRot(float roll, float pitch) {
    float cr = cos(roll), sr = sin(roll), cp = cos(pitch), sp = sin(pitch);
    float3x3 ry = float3x3(float3(cr, 0, -sr), float3(0, 1, 0), float3(sr, 0, cr));
    float3x3 rx = float3x3(float3(1, 0, 0), float3(0, cp, -sp), float3(0, sp, cp));
    return rx * ry;
}

static float3 glassBedAt(float2 wp, texture2d<float> bed, constant PondUniforms& u) {
    float2 buv = (wp / u.u0.xy) * u.bedXform.xy + u.bedXform.zw;
    return bed.sample(bedSampler, buv).rgb;
}

static float4 glassCover(float3 c, float2 p, float2 g, texture2d<float> cover, texture2d<float> bed,
                         constant PondUniforms& u) {
    float a = u.coverA.x;
    float2 hb = u.coverRect.zw;
    float side = 2.0 * min(hb.x, hb.y);
    float lift = u.coverA.w;
    bool solid = u.glass.y > 0.5;
    float T = solid ? max(4.0, side * 0.065) : clamp(side * 0.13, 8.0, 26.0);   // 厚度（CD 盒薄一点）
    float hz = T * 0.5;
    float rb = solid ? min(T * 0.18, 2.5) : min(T * 0.42, 7.0);   // 倒角半径（CD 盒是硬边）
    float R = solid ? min(3.0, min(hb.x, hb.y)) : min(u.coverA.y, min(hb.x, hb.y));   // CD 盒是方角
    float roll = u.glass.z, pitch = u.glass.w;
    // 实体盒默认往屏幕下沿那边微微躺一点，露出朝人的那条侧边（不然正上方看下去跟一张平图没区别）
    if (solid) { roll = 0.0; pitch = -0.30; }   // 静止平放，下沿微抬露出朝人的书脊；不跟陀螺仪   // 下沿、右沿抬起，露出朝人的两条侧边
    // 转的时候让最低那条边刚好贴着池底（不穿底）
    float zc = hz + sqrt(sin(roll) * sin(roll) * hb.x * hb.x + sin(pitch) * sin(pitch) * hb.y * hb.y + 0.25) - 0.5
             + lift * T * 1.5;
    // 透视相机：在封面正上方、往屏幕下沿偏（跟水面合成的视线一致：从下边看向远处）
    float Ez = side * 2.4, Ey = side * 1.3;
    float3 E = float3(0.0, Ey, Ez);
    // 方块挪一点，让不倾斜时顶面中心正好投在封面落点上（点封面的命中区不变）
    float3 B = float3(0.0, Ey * (zc + hz) / Ez, zc);
    float reach = 26.0 + lift * 40.0 + T * 1.5;
    float2 rel0 = p - u.coverRect.xy;
    if (any(abs(rel0 - B.xy) > hb + reach)) return float4(c, 0.0);

    float3 Ld = normalize(u.lightDir.xyz);
    // ---- 软阴影 + 玻璃聚光：光从 L 方向打下来，方块悬高 zc → 影子往 -L 偏；影子边一圈被玻璃聚成亮纹
    float2 shOff = u.coverB.xy + B.xy - Ld.xy / max(Ld.z, 0.3) * (zc - hz) * 0.9;
    float sw = 6.0 + lift * 26.0 + zc * 0.35;
    float sd = coverSD(rel0 - shOff, hb * 1.02, R);
    float sh = (1.0 - smoothstep(-sw * 0.7, sw, sd)) * (0.46 - 0.26 * lift) * a;
    c *= 1.0 - sh;
    float ring = exp(-pow((sd + T * 0.35) / (2.5 + T * 0.18), 2.0));
    float inner = (1.0 - smoothstep(-T, T * 0.2, sd)) * 0.25;
    c += u.light.rgb * (ring * 0.22 + inner * 0.10) * u.tint.w * (1.0 - lift) * a;

    // ---- 视线：眼睛 E → 池底点 P（水面坡度把它轻轻扭一下，跟瓷砖一样被波纹带着晃）
    float2 rel = rel0 - g * u.u0.w * 0.6 * (1.0 + lift * 1.5);
    float3 P = float3(rel, 0.0);
    float3 rdW = P - E;
    float tFloor = length(rdW);
    rdW /= tFloor;
    float3x3 M = glassRot(roll, pitch);
    float3x3 Mt = transpose(M);
    float3 ro = Mt * (E - B);
    float3 rd = Mt * rdW;
    // 包围盒求进出区间
    float3 bx = float3(hb + 1.0, hz + 1.0);
    float3 inv = 1.0 / (rd + 1e-6);
    float3 t0 = (-bx - ro) * inv, t1 = (bx - ro) * inv;
    float3 tmn = min(t0, t1), tmx = max(t0, t1);
    float tin = max(max(tmn.x, tmn.y), tmn.z), tout = min(min(tmx.x, tmx.y), min(tmx.z, tFloor));
    if (tin >= tout || tout <= 0.0) return float4(c, 0.0);
    float t = max(tin, 0.0), dmin = 1e5, tmin = t;
    bool hit = false;
    for (int i = 0; i < 28; i++) {
        float d = glassBoxSD(ro + rd * t, hb, R, hz, rb);
        if (d < dmin) { dmin = d; tmin = t; }
        if (d < 0.02) { hit = true; break; }
        t += max(d, 0.08);
        if (t > tout) break;
    }
    // 轮廓抗锯齿：没打中但擦边 → 按最近距离给覆盖度
    float cov = hit ? 1.0 : 1.0 - smoothstep(0.0, 0.9, dmin);
    if (cov <= 0.0) return float4(c, 0.0);
    if (!hit) t = tmin;
    float3 q = ro + rd * t;
    float2 e = float2(0.25, -0.25);
    float3 nL = normalize(e.xyy * glassBoxSD(q + e.xyy, hb, R, hz, rb) + e.yyx * glassBoxSD(q + e.yyx, hb, R, hz, rb)
                        + e.yxy * glassBoxSD(q + e.yxy, hb, R, hz, rb) + e.xxx * glassBoxSD(q + e.xxx, hb, R, hz, rb));
    float3 n = M * nL;
    float3 V = -rdW;
    float nv = saturate(dot(n, V));
    float F = 0.04 + 0.96 * pow(1.0 - nv, 5.0);

    // ---- 实体 CD 盒：顶面直接是封面，四边是封面边缘颜色压暗（跟上半屏书脊一个颜色），外面一层塑料光泽
    if (solid) {
        // 贴图 = 上面正方形封面 + 下面一条书脊（App 侧拼好，书脊高 = 边长 × 0.065，跟上半屏盒子一样）
        const float sq = 1.0 / 1.065;
        float2 uvTop = clamp(q.xy / (2.0 * hb) + 0.5, 0.0, 1.0);
        uvTop.y = 1.0 - uvTop.y;
        float3 ic = cover.sample(linSampler, float2(uvTop.x, uvTop.y * sq), bias(u.coverA.z)).rgb;
        float up = dot(nL, float3(0, 0, 1));
        float3 Ld0 = normalize(u.lightDir.xyz);
        float lam = 0.55 + 0.45 * saturate(dot(n, Ld0));
        float3 sc;
        if (up > 0.6) {
            sc = ic * mix(float3(1.0), u.tint.rgb, 0.25);
        } else {
            float zv = clamp((hz - q.z) / (2.0 * hz), 0.0, 1.0);
            if (abs(nL.y) > 0.5) {
                // 朝人那条侧边 = 书脊：小封面 + 歌名歌手
                sc = cover.sample(linSampler, float2(uvTop.x, sq + zv * (1.0 - sq) * 0.98 + 0.002), 0.0).rgb;
            } else {
                // 其他三条边：书脊底色
                sc = cover.sample(linSampler, float2(0.97, sq + (1.0 - sq) * 0.5), 0.0).rgb;
            }
        }
        sc *= up > 0.6 ? lam : 0.95;
        // 焦散照在盒子上
        float cs2 = causticField((B.xy + (M * q).xy + u.coverRect.xy) / u.deep.w * 1.35, u.beat.y * 1.15 + 3.7);
        sc *= 0.97 + u.tint.w * cs2 * 0.10;
        // 塑料壳：菲涅尔反一点环境 + 顶面一道窄高光
        float3 Rv0 = reflect(-V, n);
        float3 env0 = mix(u.deep.rgb * 1.4 + 0.04, mix(u.skyTop.rgb, u.light.rgb, 0.4), saturate(Rv0.z * 0.8 + 0.2));
        sc = mix(sc, env0, saturate(F * (up > 0.6 ? 0.9 : 0.12)));   // 侧面掠射角菲涅尔会把书脊洗白，压低
        float3 H0 = normalize(Ld0 + V);
        sc += u.light.rgb * (pow(saturate(dot(n, H0)), 120.0) * 0.9) * mix(1.0, u.look.x, 0.5) * (1.0 - lift * 0.6);
        return float4(mix(c, sc, cov * a), cov * a);
    }

    // ---- 折射进玻璃 → 底面（封面印在底面，四周留一圈透明玻璃边）
    float3 rr = refract(rdW, n, 1.0 / 1.42);
    if (dot(rr, rr) < 1e-4) rr = rdW;
    float3 rrL = Mt * rr;
    float tb = (-hz - q.z) / min(rrL.z, -0.05);
    float3 qb = q + rrL * tb;
    float pathLen = tb;
    float margin = rb * 0.9 + 1.5;
    float2 ib = hb - margin;
    float3 qbW = B + M * qb;
    float3 col;
    float ci = coverSD(qb.xy, ib, max(R - margin, 1.0));
    float inImg = 1.0 - smoothstep(-0.8, 0.8, ci);
    // 透过玻璃看到的池底：出了底面再沿折射后的方向落到池底
    float2 floorP = qbW.xy + rr.xy / max(-rr.z, 0.25) * qbW.z;
    float3 bedc = glassBedAt(floorP + u.coverRect.xy, bed, u);
    float3 img = bedc;
    if (inImg > 0.0) {
        float2 tuv = qb.xy / (2.0 * min(ib.x, ib.y)) + 0.5;
        float3 ic = cover.sample(linSampler, tuv, bias(u.coverA.z)).rgb;
        float lum = dot(ic, float3(0.299, 0.587, 0.114));
        ic = mix(float3(lum), ic, 0.96);
        ic *= mix(float3(1.0), u.tint.rgb, 0.35);
        img = mix(bedc, ic, inImg);
    }
    // 玻璃里面也有焦散流动（玻璃把光再聚一次，比池底的细一点、亮一点）
    float cs = causticField((qbW.xy + u.coverRect.xy) / u.deep.w * 1.35, u.beat.y * 1.15 + 3.7);
    img *= 0.97 + u.tint.w * cs * 0.28;
    img += u.light.rgb * cs * 0.05 * u.tint.w;
    // 玻璃吸收：路径越长越青绿（侧面、倒角看起来是厚玻璃的颜色）
    float3 absorb = pow(float3(0.80, 0.96, 0.93), float3(pathLen / T * 1.3));
    col = img * absorb;

    // ---- 反射：菲涅尔亮边（越斜看越亮）+ 环境（深水色 → 水面亮色）
    float3 Rv = reflect(-V, n);
    float3 env = mix(u.deep.rgb * 1.6 + 0.05, mix(u.skyTop.rgb, u.light.rgb, 0.4) * 1.15, saturate(Rv.z * 0.8 + 0.2));
    float edgeK = 1.0 - smoothstep(0.55, 0.98, nv);       // 倒角/侧面
    col = mix(col, env, saturate(F * 1.6 + edgeK * 0.22));
    col += u.light.rgb * pow(1.0 - nv, 3.0) * 0.35;        // 轮廓一圈亮边

    // ---- 高光：顶面一条长条形光带（像一条窗光照在玻璃上）——位置由反射向量和光源方向决定，倾斜时扫过顶面
    // 光带方向：光源方向往旁边拧一点，让光带斜着压过顶面（像窗光），中心位置 = 光源在反射里的位置
    float2 Lh = normalize(normalize(Ld.xy + float2(1e-4, 0.0)) + float2(0.55, 0.25));
    float band = dot(Rv.xy - (-normalize(float3(0.0, Ey, Ez)).xy), Lh);
    float strip = exp(-pow((band - 0.02) / 0.022, 2.0)) + exp(-pow((band + 0.075) / 0.010, 2.0)) * 0.55;
    float glow = exp(-pow((band - 0.02) / 0.11, 2.0)) * 0.10;
    float3 H = normalize(Ld + V);
    float nh = saturate(dot(n, H));
    float spec = pow(nh, 90.0) * 1.4 * (1.0 - nv * 0.6) + pow(nh, 900.0) * 2.0;   // 倒角迎光那边的亮边
    float topK = smoothstep(0.80, 0.97, dot(n, M[2]));              // 只在顶面平的那块画光带
    col += u.light.rgb * ((strip * 0.75 + glow) * topK * (0.4 + 0.6 * nv) + spec) * mix(1.0, u.look.x, 0.5) * (1.0 - lift * 0.6);
    return float4(mix(c, col, cov * a), cov * a);
}

// 返回 rgb + 玻璃覆盖度（瓷砖 = 0）：玻璃自己算了焦散，池底那层焦散在玻璃上收着点，免得两层花纹叠在一起
static float4 bedCover(float3 c, float2 p, float2 g, float2 gLow, texture2d<float> cover, texture2d<float> bed,
                       constant PondUniforms& u) {
    float a = u.coverA.x;
    if (a <= 0.001) return float4(c, 0.0);
    if (u.glass.x > 0.5) return glassCover(c, p, g, cover, bed, u);
    float2 hb = u.coverRect.zw;
    float2 rel = p - u.coverRect.xy;
    float lift = u.coverA.w;
    float reach = 18.0 + lift * 40.0;
    if (any(abs(rel) > hb + reach)) return float4(c, 0.0);
    float r = min(u.coverA.y, min(hb.x, hb.y));
    // 接触暗影：落定时紧贴四周一圈；离底越高越偏、越淡、越糊
    float sw = 5.0 + lift * 26.0;
    float sd = coverSD(rel - u.coverB.xy, hb, r);
    float sh = (1.0 - smoothstep(-sw * 0.6, sw, sd)) * (0.50 - 0.28 * lift) * a;
    c *= 1.0 - sh;
    // 封面本体：按水面坡度错位采样。封面里面只跟大起伏整张轻晃（gLow = 封面范围平均坡度），
    // 局部细波按「封面水波强度」coverB.w 留一点——不然五官被扯得滑稽；四周 16pt 一圈保留原来的扭动。
    float d0 = coverSD(rel, hb, r);
    float inner = (1.0 - smoothstep(-16.0, -2.0, d0)) * (1.0 - lift);
    float k = u.coverB.w;
    float2 ge = mix(g, gLow * 0.6 + g * k * 0.5, inner);
    float2 q = rel - ge * u.u0.w * (1.0 + lift * 1.5);
    float d = coverSD(q, hb, r);
    float soft = 1.1 + lift * 7.0;
    float m = (1.0 - smoothstep(-soft, soft, d)) * a;
    if (m <= 0.0) return float4(c, 0.0);
    float2 tuv = q / (2.0 * min(hb.x, hb.y)) + 0.5;
    float3 col = cover.sample(linSampler, tuv, bias(u.coverA.z)).rgb;
    // 水里的颜色：去一点饱和、压一点对比、偏池水青绿、混一点深水色
    float lum = dot(col, float3(0.299, 0.587, 0.114));
    col = mix(float3(lum), col, 0.88);
    col = mix(float3(0.32), col, 0.92);
    col *= mix(float3(1.0), u.tint.rgb * float3(0.90, 1.0, 0.98), 0.75);
    col = mix(col, u.deep.rgb * 2.2, 0.06);
    // 边缘一圈压暗（压在石头上的厚度感）
    col *= 1.0 - 0.30 * smoothstep(-16.0, 0.0, d);
    col += u.coverB.z;
    // a 通道 = 封面内部遮罩：池底这步拿它把焦散减半，水面那步拿它压折射（不分色散、少扭）
    return float4(mix(c, col, m), m * inner * 0.72);
}

// 水底歌名：App 画好的立体字（浅色字面 + 右下深色侧面 + 薄暗描边，预乘 alpha）贴在池底。
// 比封面扭得轻、焦散只吃一部分，字保持清楚；底下压一圈很淡的接触暗影，跟石头分开。
// 返回 rgb = 合成后的颜色，a = 字的覆盖度（写进水下层 alpha → 水面那步对字少折射、少倒影）。
static float4 bedCaption(float3 c, float2 p, float2 g, float amt, float3 addc,
                         texture2d<float> cap, constant PondUniforms& u) {
    float a = u.capA.x;
    if (a <= 0.001) return float4(c, 0.0);
    float2 hb = u.capRect.zw;
    float2 rel = p - u.capRect.xy;
    if (any(abs(rel) > hb + 10.0)) return float4(c, 0.0);
    float2 q = rel - g * u.u0.w * u.capA.y;
    float2 span = 2.0 * hb;
    float sh = cap.sample(linSampler, (q - float2(2.0, 3.0)) / span + 0.5, bias(2.5)).a;
    c *= 1.0 - 0.32 * sh * a;
    float2 tuv = q / span + 0.5;
    if (any(tuv < 0.0) || any(tuv > 1.0)) return float4(c, 0.0);
    float4 t = cap.sample(linSampler, tuv);
    float k = mix(1.0, amt, u.capA.z);
    float3 col = t.rgb * k + addc * u.capA.z * t.a;
    return float4(c * (1.0 - t.a * a) + col * a, t.a * a);
}

// ---------------------------------------------------------------- 池底 + 焦散
fragment float4 pond_bed(FSOut in [[stage_in]],
                         texture2d<float> bed [[texture(0)]],
                         texture2d<float> hm [[texture(1)]],
                         texture2d<float> field [[texture(2)]],
                         texture2d<float> cover [[texture(3)]],
                         texture2d<float> caption [[texture(4)]],
                         constant PondUniforms& u [[buffer(0)]]) {
    float2 uv = in.uv;
    float2 p = uv * u.u0.xy;
    float t = u.u0.z;
    float2 buv = uv * u.bedXform.xy + u.bedXform.zw;
    float3 c = bed.sample(bedSampler, buv).rgb;

    float2 g;
    float lap;
    if (u.extra.z > 0.5) {
        float3 f = field.sample(linSampler, uv).xyz;
        g = f.xy; lap = f.z;
    } else {
        g = surfGrad(hm, uv, u);
        float e = max(1.5, u.misc.w);
        float2 du = float2(e / u.u0.x, 0), dv = float2(0, e / u.u0.y);
        float h0 = hm.sample(linSampler, uv).x;
        lap = (hm.sample(linSampler, uv + du).x + hm.sample(linSampler, uv - du).x
             + hm.sample(linSampler, uv + dv).x + hm.sample(linSampler, uv - dv).x - 4.0 * h0) / (e * e);
    }

    float2 gLow = g;
    if (u.coverA.x > 0.001 && u.glass.x < 0.5) {
        float2 rc = p - u.coverRect.xy;
        if (all(abs(rc) < u.coverRect.zw + 20.0)) {
            float2 cc0 = u.coverRect.xy / u.u0.xy, hh = u.coverRect.zw * 0.6 / u.u0.xy;
            if (u.extra.z > 0.5) {
                gLow = (field.sample(linSampler, cc0).xy + field.sample(linSampler, cc0 + hh).xy + field.sample(linSampler, cc0 - hh).xy
                      + field.sample(linSampler, cc0 + float2(hh.x, -hh.y)).xy + field.sample(linSampler, cc0 + float2(-hh.x, hh.y)).xy) * 0.2;
            } else {
                gLow = (surfGrad(hm, cc0, u) + surfGrad(hm, cc0 + hh, u) + surfGrad(hm, cc0 - hh, u)
                      + surfGrad(hm, cc0 + float2(hh.x, -hh.y), u) + surfGrad(hm, cc0 + float2(-hh.x, hh.y), u)) * 0.2;
            }
        }
    }
    float4 bc = bedCover(c, p, g, gLow, cover, bed, u);
    c = bc.rgb;
    float cs = causticField(p / u.deep.w + g * 9.0, u.beat.y);
    float focus = clamp(-lap * 14.0, -0.55, 1.8);
    float ca = u.tint.w * (1.0 + u.beat.x * 0.6) * (1.0 - 0.7 * bc.a);
    float amt = 0.80 + ca * (cs * 0.95 + focus * 0.55);
    amt = mix(amt, amt + 0.14, bc.a);
    // 反光调低时焦散最亮那截也收一收（不过曝）；look.x = 1 原样
    amt -= max(amt - 1.25, 0.0) * (1.0 - u.look.x) * 0.8;
    c *= amt;
    float3 addc = u.light.rgb * ca * (cs * 0.05 + max(focus, 0.0) * 0.05);
    c += addc;
    // alpha：水下层的 alpha = 鱼/字的覆盖度，水面合成时拿它当遮罩；池底只有水底歌名写一点
    float4 cc = bedCaption(c, p, g, amt, addc, caption, u);
    return float4(cc.rgb * u.light.rgb * u.light.w, max(cc.a * 0.45, bc.a * mix(1.1, 0.4, u.coverB.w)));
}

// ---------------------------------------------------------------- 焦散（半分辨率）
// 焦散是全屏最贵的一步（两层 Voronoi，每像素 18 次哈希），按半分辨率算好存起来，
// 池底和鱼背直接采样。亮纹本身是柔的，半分辨率插值后看不出差别。
fragment float4 pond_caustic(FSOut in [[stage_in]],
                             texture2d<float> field [[texture(0)]],
                             constant PondUniforms& u [[buffer(0)]]) {
    float2 uv = in.uv;
    float2 p = uv * u.u0.xy;
    float3 f = field.sample(linSampler, uv).xyz;
    float cs = causticField(p / u.deep.w + f.xy * 9.0, u.beat.y);
    float focus = clamp(-f.z * 14.0, -0.55, 1.8);
    return float4(cs, focus, 0, 1);
}

// 池底（省电版）：焦散从半分辨率图里取，池底纹理仍是全分辨率
fragment float4 pond_bed_lite(FSOut in [[stage_in]],
                              texture2d<float> bed [[texture(0)]],
                              texture2d<float> caus [[texture(1)]],
                              texture2d<float> field [[texture(2)]],
                              texture2d<float> cover [[texture(3)]],
                              texture2d<float> caption [[texture(4)]],
                              constant PondUniforms& u [[buffer(0)]]) {
    float2 uv = in.uv;
    float2 buv = uv * u.bedXform.xy + u.bedXform.zw;
    float3 c = bed.sample(bedSampler, buv).rgb;
    float2 g = 0.0;
    float gm = 0.0;
    if (u.coverA.x > 0.001) {
        // 水底封面要水面坡度：只有封面开着才多采这一次
        g = field.sample(linSampler, uv).xy;
        float2 gLow = g;
        if (u.glass.x < 0.5) {
            float2 cc0 = u.coverRect.xy / u.u0.xy, hh = u.coverRect.zw * 0.6 / u.u0.xy;
            gLow = (field.sample(linSampler, cc0).xy + field.sample(linSampler, cc0 + hh).xy + field.sample(linSampler, cc0 - hh).xy
                  + field.sample(linSampler, cc0 + float2(hh.x, -hh.y)).xy + field.sample(linSampler, cc0 + float2(-hh.x, hh.y)).xy) * 0.2;
        }
        float4 bc = bedCover(c, uv * u.u0.xy, g, gLow, cover, bed, u);
        c = bc.rgb; gm = bc.a;
    }
    float2 k = caus.sample(linSampler, uv).xy;
    float cs = k.x, focus = k.y;
    float ca = u.tint.w * (1.0 + u.beat.x * 0.6) * (1.0 - 0.7 * gm);
    float amt = 0.80 + ca * (cs * 0.95 + focus * 0.55);
    amt = mix(amt, amt + 0.14, gm);
    amt -= max(amt - 1.25, 0.0) * (1.0 - u.look.x) * 0.8;
    c *= amt;
    float3 addc = u.light.rgb * ca * (cs * 0.05 + max(focus, 0.0) * 0.05);
    c += addc;
    float4 cc = u.capA.x > 0.001 ? bedCaption(c, uv * u.u0.xy, g, amt, addc, caption, u) : float4(c, 0.0);
    return float4(cc.rgb * u.light.rgb * u.light.w, max(cc.a * 0.45, gm * mix(1.1, 0.4, u.coverB.w)));
}

// ---------------------------------------------------------------- 鱼（精灵蒙皮到程序化脊柱上）
#define SPINE_N 14
#define FISH_SEG 40
struct FishGPU {
    float4 a;               // length, width, headSign(+1 精灵头朝右), alpha
    float4 b;               // depth, gulp, shadowDX, shadowDY
    float4 c;               // bank(侧身弧度), rest(静止 0–1), seed, 0
    float2 spine[SPINE_N];  // 头 → 尾（已叠加游泳行波）
};
// tx / ty：精灵图 +u / +v 方向在屏幕上的朝向（把质感贴图里的法线转到屏幕）；outw：鳍「往外」的方向（判背光）
struct FishOut { float4 pos [[position]]; float2 uv; float2 world; float alpha; float depth; float edge;
                 float2 tx; float2 ty; float2 outw; float bank; float sv; float rowA; float rowB; };

static float2 catmull(float2 p0, float2 p1, float2 p2, float2 p3, float t) {
    float t2 = t * t, t3 = t2 * t;
    return 0.5 * ((2.0 * p1) + (-p0 + p2) * t + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2 + (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3);
}

static float2 spineAt(constant FishGPU& f, float s) {
    // 超出头/尾两端时沿端点切线外推。以前直接 clamp：嘴尖(s<0)几个采样点全落在同一个点上，
    // 切线退化成固定的 +x 方向，鱼头最前一排顶点被拧成横杆（看起来像一根歪的“胡须”）。
    if (s < 0.0) {
        float2 d = f.spine[0] - f.spine[1];
        return f.spine[0] + d * (-s * float(SPINE_N - 1));
    }
    if (s > 1.0) {
        float2 d = f.spine[SPINE_N - 1] - f.spine[SPINE_N - 2];
        return f.spine[SPINE_N - 1] + d * ((s - 1.0) * float(SPINE_N - 1));
    }
    float x = s * float(SPINE_N - 1);
    int i = min(int(floor(x)), SPINE_N - 2);
    float t = x - float(i);
    float2 p0 = f.spine[max(i - 1, 0)], p1 = f.spine[i], p2 = f.spine[i + 1], p3 = f.spine[min(i + 2, SPINE_N - 1)];
    if (i == 0) p0 = p1 * 2.0 - p2;
    if (i + 2 > SPINE_N - 1) p3 = p2 * 2.0 - p1;
    return catmull(p0, p1, p2, p3, t);
}

static FishOut fishVertex(uint vid, constant FishGPU& f, constant PondUniforms& u, bool shadow) {
    float seg = float(vid / 2);
    float side = float(vid % 2);
    // 精灵最前端稍微伸出脊柱头一点（嘴），尾鳍超出最后一节
    float s = seg / float(FISH_SEG);           // 0 = 头, 1 = 尾
    float sp = s * 1.04 - 0.02;
    float2 c = spineAt(f, sp);
    float2 c2 = spineAt(f, sp + 0.02), c1 = spineAt(f, sp - 0.02);
    float2 tan = normalize(c1 - c2 + float2(1e-5, 0));   // 指向头
    float2 nrm = float2(-tan.y, tan.x);
    float w = f.a.y;
    // 侧身：鱼身绕脊柱转，俯视看到的宽度变窄一点，整条往倾斜那侧偏一点（尾巴基本不跟着倾）
    float bodyK = 1.0 - smoothstep(0.55, 0.85, s);
    float bank = f.c.x * bodyK;
    float sideSign = side - 0.5;               // -0.5 右侧 / +0.5 左侧
    float hw = w * (1.0 - 0.16 * abs(bank));
    // 停下来时鳃盖跟着呼吸一张一合（头后一小段微微鼓起）；胸鳍划水在片元里做，不撑鱼身
    float t = u.u0.z + f.c.z;
    float rest = f.c.y;
    float gill = exp(-pow((s - 0.14) / 0.035, 2.0)) * (sin(t * 3.4) * 0.5 + 0.5);
    hw *= 1.0 + rest * gill * 0.03;
    float2 world = c + nrm * (sideSign * 2.0 * hw * 0.5 + bank * w * 0.06) * (shadow ? 1.08 : 1.0);
    if (shadow) world += f.b.zw;
    FishOut o;
    o.pos = float4(world.x / u.u0.x * 2.0 - 1.0, 1.0 - world.y / u.u0.y * 2.0, 0, 1);
    float uu = f.a.z > 0.0 ? 1.0 - s : s;
    // 背面朝上看：侧边 side=0 是鱼的右侧。精灵头朝右时上缘(v=0)是左侧
    o.uv = float2(uu, side);
    o.world = world;
    o.alpha = f.a.w;
    o.depth = f.b.x;
    o.edge = side;
    o.tx = tan * (f.a.z > 0.0 ? 1.0 : -1.0);
    o.ty = nrm;
    float tailw = smoothstep(0.72, 0.95, s);
    o.outw = nrm * (side - 0.5) * 2.0 * (1.0 - tailw) - tan * tailw;
    o.bank = bank;
    o.sv = s;
    // 胸鳍划水：两侧交替，往前收、往后划（只在停/慢游时；游起来鳍贴身）
    float row = rest * 0.018;
    o.rowA = sin(t * 4.6) * row;
    o.rowB = sin(t * 4.6 + 2.6) * row;
    return o;
}

vertex FishOut pond_fish_vertex(uint vid [[vertex_id]], constant PondUniforms& u [[buffer(0)]],
                                constant FishGPU& f [[buffer(1)]]) { return fishVertex(vid, f, u, false); }
vertex FishOut pond_fish_shadow_vertex(uint vid [[vertex_id]], constant PondUniforms& u [[buffer(0)]],
                                       constant FishGPU& f [[buffer(1)]]) { return fishVertex(vid, f, u, true); }

fragment float4 pond_fish_fragment(FishOut in [[stage_in]], texture2d<float> tex [[texture(0)]],
                                   texture2d<float> caus [[texture(1)]],
                                   texture2d<float> mat [[texture(2)]],
                                   constant PondUniforms& u [[buffer(0)]]) {
    // 越深越糊、越偏水色、越暗（比以前收一些：鱼要看得清）
    float d = in.depth;
    // 纹理是直通 alpha（非预乘），透明区已外扩成鱼身颜色——不能再除 alpha，否则半透明边被放大成亮白边
    float2 uv = in.uv;
    if (u.look.y > 0.5 && (in.rowA != 0.0 || in.rowB != 0.0)) {
        // 胸鳍：头后 0.2–0.42 段的鳍膜像素沿鱼身前后错动（鱼身本身不动）
        float pect = exp(-pow((in.sv - 0.31) / 0.08, 2.0));
        float fin0 = mat.sample(linSampler, uv).z;
        float du = (uv.y < 0.5 ? in.rowA : in.rowB) * pect * smoothstep(0.15, 0.6, fin0);
        uv.x += du;
    }
    float4 s = tex.sample(linSampler, uv, bias(d * 0.7));
    float3 c = s.rgb;
    // 鱼背上也有焦散，越浅越明显
    float cs = u.extra.z > 0.5 ? caus.sample(linSampler, in.world / u.u0.xy).x
                               : causticField(in.world / u.deep.w, u.beat.y);
    float causK = u.tint.w * (1.0 + u.beat.x * 0.6) * cs;
    c *= 0.88 + causK * (0.45 - d * 0.30);
    float a = s.a * in.alpha * (1.0 - d * 0.10);
    if (u.look.y > 0.5) {
        // ---- 鱼体质感：质感贴图（加载 sprite 时预算一次）rg = 背部法线、b = 鳍膜
        float4 m = mat.sample(linSampler, uv, bias(d * 0.7));
        float2 nt = m.xy * 2.0 - 1.0;
        float fin = m.z;
        float body = 1.0 - fin;
        // 法线从精灵坐标转到屏幕：鱼转身时法线跟着转 → 高光贴着朝光那一侧走，不是画死在贴图上
        float2 nw = nt.x * in.tx + nt.y * in.ty;
        float3 N = normalize(float3(nw, sqrt(saturate(1.0 - dot(nt, nt)))));
        // 侧身：法线绕脊柱转同样的角度 → 鱼背高光、明暗跟着往一侧滑
        float3 ax = normalize(float3(in.tx, 0.0));
        float cb = cos(in.bank), sb = sin(in.bank);
        N = N * cb + cross(ax, N) * sb + ax * dot(ax, N) * (1.0 - cb);
        float3 L = normalize(u.lightDir.xyz);
        float3 V = normalize(float3(0.0, 0.45, 1.0));
        float ndl = dot(N, L);
        // 背部隆起：迎光一侧亮、背光一侧暗（平面 ≈ 1，不改整体亮度）
        c *= mix(1.0, 0.50 + 0.68 * saturate(ndl * 1.25), body);
        // 湿润皮肤高光（Blinn-Phong 两层：宽的一层油光 + 窄的一条亮线），焦散扫过时更亮
        float3 H = normalize(L + V);
        float nh = saturate(dot(N, H));
        float wet = pow(nh, 24.0) * 0.55 + pow(nh, 160.0) * 1.70;
        wet *= body * (1.0 - d * 0.55) * (0.65 + 0.7 * saturate(causK)) * mix(1.0, u.look.x, 0.3);
        c += u.light.rgb * wet;
        // 鳍 / 尾：半透明膜。透出水色和焦散；在背光那一侧（光从鳍后面透过来）更亮
        float2 ow = in.outw;
        float back = saturate(dot(ow * rsqrt(max(dot(ow, ow), 1e-4)), -normalize(L.xy + 1e-4)));
        float3 waterc = u.tint.rgb * 0.55 + u.deep.rgb * 0.45;
        c = mix(c, c * 0.92 + waterc * 0.12, fin * 0.25);
        c += u.light.rgb * fin * (0.03 + 0.12 * back) * (0.55 + causK * 1.1) * (1.0 - d * 0.5);
        a *= 1.0 - fin * 0.15;   // 鳍尖最多透 15%，鳍根几乎不透（金鱼尾不该那么透）
    } else {
        // 背部隆起的体积感：中线亮、两侧暗
        float ridge = 1.0 - abs(in.edge - 0.5) * 2.0;
        c *= 0.86 + 0.22 * ridge;
    }
    float3 water = c * u.tint.rgb * 0.7 + u.deep.rgb * 0.3;
    c = mix(c, water, saturate(0.05 + d * 0.55));
    return float4(c * a * u.light.w, a);
}

fragment float4 pond_fish_shadow_fragment(FishOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
    // 浅水鱼影子清晰，深水鱼的影子离得近但更糊
    float a = tex.sample(linSampler, in.uv, bias(2.0 + (1.0 - in.depth) * 2.5)).a * in.alpha * (0.38 - in.depth * 0.12);
    return float4(0, 0, 0, a);
}

// ---------------------------------------------------------------- 粒子：水珠 / 气泡 / 泡沫圈
struct PartGPU { float4 a; float4 b; };   // a: x y radius kind | b: age/life, z, seed, 0
struct PartOut { float4 pos [[position]]; float2 q; float kind; float t; float seed; float z; float radius; float2 world; };

vertex PartOut pond_particle_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                    constant PondUniforms& u [[buffer(0)]],
                                    const device PartGPU* parts [[buffer(1)]]) {
    PartGPU p = parts[iid];
    float kind = p.a.w;
    float t = p.b.x;
    float r = p.a.z;
    float2 c = p.a.xy;
    float ext;
    if (kind < 0.5) {            // 水珠：越高越大（离镜头近），并往"上"偏一点（视角略斜）
        r *= 1.0 + p.b.y / 260.0;
        c.y -= p.b.y * 0.35;
        ext = r * 2.6;
    } else if (kind < 1.5) {     // 气泡
        ext = r * 1.6;
    } else {                     // 泡沫圈：半径向外扩张
        float e = 1.0 - pow(1.0 - saturate(t), 2.6);
        r = r * (0.35 + 0.95 * e);
        ext = r * 1.5 + 6.0;
    }
    float2 q = float2(float(vid & 1), float((vid >> 1) & 1)) * 2.0 - 1.0;
    float2 w = c + q * ext;
    PartOut o;
    o.pos = float4(w.x / u.u0.x * 2.0 - 1.0, 1.0 - w.y / u.u0.y * 2.0, 0, 1);
    o.q = q * ext;
    o.kind = kind; o.t = t; o.seed = p.b.z; o.z = p.b.y; o.radius = r; o.world = w;
    return o;
}

fragment float4 pond_particle_fragment(PartOut in [[stage_in]], constant PondUniforms& u [[buffer(0)]],
                                       texture2d<float> sky [[texture(0)]]) {
    float d = length(in.q);
    float r = in.radius;
    if (in.kind < 0.5) {
        // 水珠：小透镜，边缘暗、中间映出天空、左上一点高光
        float k = d / r;
        if (k > 1.25) discard_fragment();
        float body = 1.0 - smoothstep(0.85, 1.05, k);
        float rim = smoothstep(0.55, 1.0, k) * body;
        float2 sv = float2(0.5) + in.q / r * 0.18;
        float3 skyc = u.extra.y > 0.5 ? sky.sample(linSampler, sv).rgb : u.skyTop.rgb;
        float3 c = mix(skyc * 1.05, skyc * 0.35, rim);
        float spec = exp(-dot(in.q / r - float2(-0.35, -0.38), in.q / r - float2(-0.35, -0.38)) * 28.0);
        c += u.light.rgb * spec * 1.6;
        float a = body * 0.92 * saturate(in.z / 6.0 + 0.4);
        return float4(c * a, a);
    } else if (in.kind < 1.5) {
        // 气泡：薄壁圆环 + 高光点，越到末尾越淡
        float k = d / r;
        float ring = exp(-pow((k - 0.85) / 0.16, 2.0));
        float inner = (1.0 - smoothstep(0.75, 0.95, k)) * 0.10;
        float spec = exp(-dot(in.q / r - float2(-0.3, -0.35), in.q / r - float2(-0.3, -0.35)) * 40.0);
        float fade = (1.0 - smoothstep(0.7, 1.0, in.t)) * smoothstep(0.0, 0.08, in.t);
        float a = (ring * 0.55 + inner + spec * 0.9) * fade;
        float3 c = mix(u.skyTop.rgb, float3(1.0), 0.6);
        return float4(c * a, a);
    } else {
        // 泡沫圈：破碎的白色细环，扩张时变薄变淡
        float th = mix(5.5, 1.4, in.t);
        float ring = exp(-pow((d - r) / th, 2.0));
        float ang = atan2(in.q.y, in.q.x);
        float br = vnoise(float2(ang * 6.0 + in.seed * 30.0, d * 0.25)) + 0.5;
        float br2 = vnoise(float2(ang * 17.0 - in.seed * 11.0, d * 0.6 + 3.0)) + 0.5;
        float foam = ring * smoothstep(0.25, 0.75, br * 0.7 + br2 * 0.5);
        // 中心的浑白水花（入水瞬间）
        float core = exp(-d * d / (r * r * 0.15 + 1.0)) * (1.0 - smoothstep(0.0, 0.35, in.t));
        float a = (foam * 0.75 + core * 0.55) * pow(1.0 - in.t, 1.4);
        float3 c = mix(u.light.rgb, float3(1.0), 0.5);
        return float4(c * a, a);
    }
}

// ---------------------------------------------------------------- 字
struct GlyphInst { float4 a; float4 b; float4 color; };   // a: x y w h | b: rot alpha blur depth
struct GlyphOut { float4 pos [[position]]; float2 uv; float alpha; float blur; float depth; float4 color; };

vertex GlyphOut pond_glyph_vertex(uint vid [[vertex_id]], constant PondUniforms& u [[buffer(0)]],
                                  constant GlyphInst& g [[buffer(1)]]) {
    float2 q = float2(float(vid & 1), float((vid >> 1) & 1));
    float2 local = (q - 0.5) * g.a.zw;
    float c = cos(g.b.x), s = sin(g.b.x);
    float2 w = g.a.xy + float2(local.x * c - local.y * s, local.x * s + local.y * c);
    GlyphOut o;
    o.pos = float4(w.x / u.u0.x * 2.0 - 1.0, 1.0 - w.y / u.u0.y * 2.0, 0, 1);
    o.uv = q;
    o.alpha = g.b.y;
    o.blur = g.b.z;
    o.depth = g.b.w;
    o.color = g.color;
    return o;
}

fragment float4 pond_glyph_fragment(GlyphOut in [[stage_in]], texture2d<float> tex [[texture(0)]],
                                    constant PondUniforms& u [[buffer(0)]]) {
    float a = tex.sample(linSampler, in.uv, bias(in.blur)).a * in.alpha * in.color.a;
    float3 c = mix(in.color.rgb, in.color.rgb * u.tint.rgb * 0.7 + u.deep.rgb * 0.3, in.depth);
    return float4(c * a, a);
}

// ---------------------------------------------------------------- 水面合成：折射 + 色散 + 倒影 + 高光
// 上半屏封面在水面（池子顶边 = 折痕）投的倒影：倒置、上实下虚、被波纹扯动、越远越糊。
// 折痕当镜面：上半屏离折痕 d 的那一行 → 池子里 y = d × 压扁；封面底边贴着折痕倒出来。
static float4 coverReflection(float2 p, float2 g, texture2d<float> cover, constant PondUniforms& u) {
    float side = u.reflA.z, squash = u.reflA.w;
    // 波纹扰动：水面坡度把倒影横向扯碎、纵向拉伸（比折射强，倒影本来就更「晃」）
    float2 q = p + g * u.u0.w * float2(3.0, 4.5);
    float bottom = u.reflA.y - side * 0.5;              // 封面底边离折痕多远
    float start = min(bottom * squash, 22.0);          // 倒影从折痕下面一点开始（不留大空档）
    float y = q.y - start;
    if (y < 0.0) return 0.0;
    float v = 1.0 - y / (side * squash);               // 1 = 封面底边（离折痕最近），0 = 顶边
    float uu = (q.x - u.reflA.x) / side + 0.5;
    if (v <= 0.0 || uu <= -0.05 || uu >= 1.05) return 0.0;
    float edge = smoothstep(0.0, 0.06, uu) * smoothstep(1.0, 0.94, uu);
    // 上实下虚：从折痕往下淡没；越往下越糊
    float fade = pow(saturate(1.0 - y / u.reflB.y), 1.4);
    float3 col = cover.sample(linSampler, float2(saturate(uu), saturate(v)), bias(0.8 + 2.6 * y / u.reflB.y)).rgb;
    // 水里的倒影：去一点饱和、压一点对比、带点池水色
    float lum = dot(col, float3(0.299, 0.587, 0.114));
    col = mix(float3(lum), col, 0.8);
    col = mix(col, col * u.tint.rgb + u.deep.rgb * 0.25, 0.3);
    return float4(col, u.reflB.x * fade * edge * smoothstep(0.0, 6.0, y));
}

fragment float4 pond_surface(FSOut in [[stage_in]],
                             texture2d<float> under [[texture(0)]],
                             texture2d<float> hm [[texture(1)]],
                             texture2d<float> sky [[texture(2)]],
                             texture2d<float> field [[texture(3)]],
                             texture2d<float> reflTex [[texture(4)]],
                             constant PondUniforms& u [[buffer(0)]]) {
    float2 uv = in.uv;
    float2 g = u.extra.z > 0.5 ? field.sample(linSampler, uv).xy : surfGrad(hm, uv, u);
    float3 n = normalize(float3(-g * 1.3, 1.0));
    // 鱼/字所在处（水下层 alpha）：折射扭得轻、不分色散、倒影压掉——
    // 否则天空倒影透过深色鱼身，看起来像鱼是半透明的
    float m = saturate(under.sample(linSampler, uv).a * 1.2);
    float2 off = -g * u.u0.w / u.u0.xy * (1.0 - 0.6 * m);
    float disp = 0.07 * (1.0 - m);
    float3 c;
    c.r = under.sample(linSampler, uv + off * (1.0 + disp)).r;
    c.g = under.sample(linSampler, uv + off).g;
    c.b = under.sample(linSampler, uv + off * (1.0 - disp)).b;
    c *= u.tint.rgb;

    float2 d = min(uv, 1.0 - uv) * u.u0.xy;
    float edge = 1.0 - smoothstep(0.0, 90.0, min(d.x, d.y));
    float far = 1.0 - uv.y;
    c = mix(c, u.deep.rgb, saturate(edge * edge * u.skyBottom.w + far * 0.12 * u.skyBottom.w));

    // 倒影：视线略斜（从下边缘看向折痕），越靠远处（上方）菲涅尔越强
    float3 V = normalize(float3(0.0, 0.55 + far * 0.5, 1.0));
    float3 R = reflect(-V, n);
    float fres = 0.02 + 0.98 * pow(1.0 - saturate(dot(n, V)), 5.0);
    float3 skyc;
    if (u.extra.y > 0.5) {
        // 倒影是镜像的：画面上方的树出现在水面远端；波纹把倒影扯碎
        float2 suv = float2(uv.x, 1.0 - uv.y * 0.85) + R.xy * float2(0.35, 0.35);
        skyc = sky.sample(linSampler, suv, bias(1.2)).rgb;
    } else {
        skyc = mix(u.skyBottom.rgb, u.skyTop.rgb, saturate(-R.y * 1.8 + 0.30));
    }
    // 夜间：倒影天空图是照片，不吃主题光照，单独按亮度压暗、变琥珀
    skyc = mix(skyc, skyc * float3(1.0, 0.62, 0.28) * u.light.w, u.extra.w);
    float lum = dot(c, float3(0.3, 0.55, 0.15));
    float refl = saturate((fres * u.extra.x + 0.05) * (1.25 - lum) + far * far * 0.12 * u.extra.x);
    // 水面反光系数：天空倒影 / 菲涅尔整体按比例压（默认 0.45），鱼和水底封面更清楚
    refl *= u.look.x;
    refl *= 1.0 - 0.85 * m;
    c = mix(c, skyc, refl);
    if (u.reflB.x > 0.001) {
        // 封面倒影压在天空倒影上；鱼/字从下面游过时让一让（和天空倒影一样）
        float4 rc = coverReflection(uv * u.u0.xy, g, reflTex, u);
        c = mix(c, rc.rgb, rc.a * (1.0 - 0.7 * m));
    }

    // 太阳高光：锐利的星点 + 柔和的光晕
    float3 L = normalize(u.lightDir.xyz);
    float3 H = normalize(L + V);
    float nh = saturate(dot(n, H));
    c += u.light.rgb * (pow(nh, 1400.0) * 1.6 + pow(nh, 120.0) * 0.05) * u.skyTop.w * u.look.x;
    // 波峰压暗/提亮，让涟漪的立体感更明显
    float slope = length(g);
    c *= 1.0 + clamp(dot(g, normalize(L.xy + 1e-4)) * 6.0, -0.12, 0.12);
    c += u.light.rgb * smoothstep(0.08, 0.35, slope) * 0.05 * mix(1.0, u.look.x, 0.5);
    // 夜间去蓝光：蓝通道压到 30%、绿通道压到 75%，整体偏琥珀
    c *= mix(float3(1.0), float3(1.0, 0.75, 0.30), u.extra.w);
    return float4(c, 1.0);
}
"""#
}
