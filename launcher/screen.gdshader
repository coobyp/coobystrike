shader_type canvas_item;
// The launcher's picture: the same spot on Lot 307 twice, as War draws it and as War (Stripped) does, torn apart down the
// middle. `seam` is where the tear is (it leans away from whatever you point at), `lit_*` how much each side is lit.
uniform sampler2D war : source_color, filter_linear;
uniform sampler2D bare : source_color, filter_linear;
uniform float seam = 0.5;
uniform float lit_war = 0.5;
uniform float lit_bare = 0.5;
uniform float shade = 0.0;     // 0..1: a panel is open, everything goes dark
uniform float jolt = 0.0;      // 0..1: a burst of glitch
uniform float calm = 0.0;      // 1: no movement

float h(vec2 p) { vec3 a = fract(p.xyx * vec3(.1031, .1030, .0973)); a += dot(a, a.yzx + 33.33); return fract((a.x + a.y) * a.z); }
float n1(float x) { float i = floor(x), f = fract(x); return mix(h(vec2(i, 3.)), h(vec2(i + 1., 3.)), f * f * (3. - 2. * f)); }

void fragment() {
	vec2 uv = UV;
	float t = TIME * (1. - calm);
	float band = floor(uv.y * 90.);
	float tick = floor(t * 9.);
	// a few rows slip sideways now and then
	float slip = step(1. - .012 - jolt * .35, h(vec2(floor(uv.y * 34.), tick))) * (h(vec2(band, tick)) - .5) * (.03 + jolt * .12);
	uv.x += slip;
	// the eye in the sky breathes; the ground holds still
	vec2 eye = vec2(.5, .375);
	vec2 d = uv - eye;
	float sky = smoothstep(.62, .45, uv.y);
	float r = length(d * vec2(1.78, 1.));
	vec2 w = uv + d * sky * (.012 * sin(t * .7 - r * 9.) + .008 * sin(t * .31));
	float a = .004 * sky * sin(t * .4 + r * 14.);
	w += vec2(-d.y, d.x) * a * 4.;

	float split = .0012 + jolt * .006 + abs(slip) * .15;
	vec3 cw = vec3(texture(war, w + vec2(split, 0.)).r, texture(war, w).g, texture(war, w - vec2(split, 0.)).b);
	vec3 cb = texture(bare, uv).rgb;
	cb += vec3(.02, .024, .034);

	// the tear: big slow teeth, small ones that jump
	float edge = seam + (n1(uv.y * 7. + t * .23) - .5) * .05 + (h(vec2(floor(uv.y * 48.), floor(t * 3.))) - .5) * .022
		+ (uv.y - .5) * -.10;
	float side = uv.x - edge;
	float on = step(0., side);
	float gw = lit_war, gb = lit_bare;
	vec3 col = mix(cw * mix(.30, .95, gw), cb * mix(.45, 1.35, gb), on);
	// blocks of one side stuck in the other near the tear
	vec2 cell = floor(uv * vec2(64., 36.));
	float stray = step(.80, h(cell + floor(t * 1.7))) * smoothstep(.075, .0, abs(side));
	col = mix(col, mix(cb * mix(.45, 1.35, gb), cw * mix(.30, .95, gw), on), stray);
	float line = exp(-abs(side) * 420.);
	col += line * mix(vec3(1., .24, .5), vec3(.18, .9, .84), on) * 1.1;

	// room for the words: dark behind the title and the bottom row
	col *= mix(1., .40, smoothstep(.27, .03, uv.y));
	col *= mix(1., .32, smoothstep(.80, .99, uv.y));
	vec2 v = UV - .5;
	col *= 1. - dot(v, v) * .75;
	col *= .93 + .07 * sin(UV.y * 720. * 2.094);
	col += (h(floor(UV * vec2(640., 360.)) + tick) - .5) * .035;
	col = mix(col, vec3(.043, .039, .071), shade * .90);
	COLOR = vec4(col, 1.);
}
