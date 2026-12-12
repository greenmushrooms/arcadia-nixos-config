// "Fireplace" — audio-reactive procedural flames for Kodi's visualization.shadertoy.
// A warm crackling fire that leaps with the music. Drop-in Shadertoy fragment:
// load it as a user preset in the Shadertoy add-on (Kodi > viz settings), or paste
// it on shadertoy.com and use the add-on's online mode. iChannel0 = audio texture
// Kodi provides; bass drives the flame height. Public-domain noise (IQ / D. Hoskins).

float hash(vec2 p){ p = fract(p*vec2(123.34,456.21)); p += dot(p,p+45.32); return fract(p.x*p.y); }
float noise(vec2 p){
    vec2 i = floor(p), f = fract(p);
    f = f*f*(3.0-2.0*f);
    float a = hash(i), b = hash(i+vec2(1,0)), c = hash(i+vec2(0,1)), d = hash(i+vec2(1,1));
    return mix(mix(a,b,f.x), mix(c,d,f.x), f.y);
}
float fbm(vec2 p){
    float v = 0.0, a = 0.5;
    for(int i=0;i<5;i++){ v += a*noise(p); p *= 2.0; a *= 0.5; }
    return v;
}
void mainImage(out vec4 fragColor, in vec2 fragCoord){
    vec2 uv = fragCoord / iResolution.xy;
    float bass   = texture(iChannel0, vec2(0.05, 0.25)).x;   // 0 if no audio bound
    float energy = 0.6 + 1.2*bass;                           // flames jump with the music
    vec2 p = uv;
    p.x = (p.x-0.5) / mix(1.0, 0.35, p.y) + 0.5;             // taper toward the top
    float t = iTime*1.5;
    float n = fbm(vec2(p.x*3.0, p.y*4.0 - t));               // noise scrolling upward
    float flame = smoothstep(0.0, 1.0, (1.0 - p.y)*energy + n*0.6 - 0.35);
    flame *= smoothstep(0.0,0.15,p.x) * smoothstep(1.0,0.85,p.x);
    vec3 col = vec3(0.06,0.02,0.0);                          // dark warm background
    col += vec3(1.0,0.25,0.05) * flame;                     // red body
    col += vec3(1.0,0.60,0.10) * pow(flame,2.0);            // orange
    col += vec3(1.0,0.90,0.60) * pow(flame,4.0);            // hot yellow/white core
    fragColor = vec4(col, 1.0);
}
