shader_type canvas_item;
// COOBYSTRIKE, drawn once into a texture (`word`) and never quite received properly: rows slip, colours come apart, and every
// few seconds the whole word tears.
uniform sampler2D word : filter_nearest;
uniform float calm = 0.0;
uniform float jolt = 0.0;

float h(vec2 p) { vec3 a = fract(p.xyx * vec3(.1031, .1030, .0973)); a += dot(a, a.yzx + 33.33); return fract((a.x + a.y) * a.z); }
float at(vec2 p) { return p.x < 0. || p.x > 1. || p.y < 0. || p.y > 1. ? 0. : texture(word, p).a; }

void fragment() {
	float t = TIME * (1. - calm);
	float beat = floor(t * 11.);
	float bad = max(jolt, step(.90, h(vec2(floor(t * 1.3), 7.))) * step(.35, h(vec2(beat, 2.))));
	vec2 uv = UV;
	float row = floor(uv.y * 26.);
	float slip = (h(vec2(row, beat)) - .5) * step(.55, h(vec2(row, beat + 9.))) * bad * .07;
	slip += sin(uv.y * 9. + t * 1.3) * .0016;
	uv.x += slip;
	uv.y += step(.93, h(vec2(floor(uv.x * 22.), beat))) * bad * .10;
	float s = .0036 + .0016 * sin(t * 2.1) + bad * .008;
	float r = at(uv + vec2(s, 0.)), g = at(uv), b = at(uv - vec2(s, 0.));
	vec3 pink = vec3(1., .24, .505), cyan = vec3(.184, .902, .839), bone = vec3(.93, .905, .84);
	vec3 col = mix(pink * r + cyan * b, bone, g);
	float glow = 0.;
	for (int i = 0; i < 12; i++) {
		float an = float(i) * .5236;
		glow += at(uv + vec2(cos(an) * .010, sin(an) * .065));
	}
	glow /= 12.;
	float solid = max(g, max(r, b));
	// phosphor rows inside the letters, and a bright line rolling down them
	col *= .80 + .20 * step(.35, fract(UV.y * 40.));
	col += bone * .5 * g * smoothstep(.05, .0, abs(fract(t * .19) * 1.4 - .2 - UV.y));
	vec3 out_c = mix(vec3(1., .16, .36) * .9, col, solid);
	COLOR = vec4(out_c, max(solid, glow * .42));
}
