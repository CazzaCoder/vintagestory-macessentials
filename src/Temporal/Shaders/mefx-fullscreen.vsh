#version 330 core
// Fullscreen triangle from gl_VertexID: draw 3 vertices with no buffers (any VAO must be bound).
// uv runs 0..1 across the target, GL orientation (0,0 = bottom left). Fragment shaders that need exact pixel
// centres use gl_FragCoord instead.
out vec2 uv;
void main(void)
{
	vec2 p = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2);
	uv = p;
	gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}
