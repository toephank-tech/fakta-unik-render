"""Villisca cinematic shots. 1280x720, 30fps.
Shot selection: frames are in blocks of 240 (8s). Shot N = frames (N-1)*240+1 .. N*240.
Dispatch e.g. start=481 end=720 for shot 3. Args after '--': start end width height.
"""
import bpy, math, sys, random
from mathutils import Vector

argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
START = int(argv[0]) if len(argv) > 0 else 1
END = int(argv[1]) if len(argv) > 1 else 240
W = int(argv[2]) if len(argv) > 2 else 1280
H = int(argv[3]) if len(argv) > 3 else 720
SHOT = (START - 1) // 240 + 1
random.seed(1912)

bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
try:
    scene.render.engine = "BLENDER_EEVEE_NEXT"
except Exception:
    scene.render.engine = "BLENDER_EEVEE"
scene.eevee.taa_render_samples = 16
scene.render.resolution_x, scene.render.resolution_y = W, H
scene.render.resolution_percentage = 100
scene.render.fps = 30
scene.frame_start, scene.frame_end = START, END
scene.render.image_settings.file_format = "PNG"
scene.view_settings.view_transform = "Filmic"
scene.view_settings.look = "Medium High Contrast"

world = bpy.data.worlds.new("World"); scene.world = world
world.use_nodes = True
bg = world.node_tree.nodes["Background"]
bg.inputs[0].default_value = (0.004, 0.008, 0.02, 1)
bg.inputs[1].default_value = 1.0

def mat(name, color, rough=0.85, metal=0.0, emit=None, es=1.0, alpha=1.0):
    m = bpy.data.materials.new(name); m.use_nodes = True
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (*color, 1)
    b.inputs["Roughness"].default_value = rough
    b.inputs["Metallic"].default_value = metal
    if alpha < 1:
        b.inputs["Alpha"].default_value = alpha
        m.surface_render_method = "BLENDED"
    if emit:
        b.inputs["Emission Color"].default_value = (*emit, 1)
        b.inputs["Emission Strength"].default_value = es
    return m

WALL = mat("wall", (0.32, 0.30, 0.27))
WALL_IN = mat("wall_in", (0.23, 0.20, 0.17))
ROOF = mat("roof", (0.05, 0.05, 0.07))
WOOD = mat("wood", (0.16, 0.10, 0.06))
DARK = mat("dark", (0.02, 0.02, 0.025))
GLASS_LIT = mat("lit", (1, 0.72, 0.35), emit=(1, 0.62, 0.25), es=2.2)
GLASS_MOON = mat("moon_glass", (0.45, 0.58, 0.8), emit=(0.35, 0.5, 0.85), es=0.9)
MOON = mat("moon", (0.9, 0.93, 1), emit=(0.85, 0.9, 1), es=3)
SHEET = mat("sheet", (0.55, 0.53, 0.5))
BLANKET = mat("blanket", (0.18, 0.16, 0.22))
STEEL = mat("steel", (0.4, 0.43, 0.48), rough=0.35, metal=0.85)
FOG = mat("fog", (0.5, 0.6, 0.8), alpha=0.10)
EMBER = mat("ember", (1, 0.35, 0.05), emit=(1, 0.3, 0.03), es=4)
CLOTH = mat("cloth", (0.42, 0.4, 0.38))
GROUND = mat("ground", (0.03, 0.045, 0.03))

def box(name, loc, scale, material, rot=(0, 0, 0)):
    bpy.ops.mesh.primitive_cube_add(size=1, location=loc, rotation=rot)
    o = bpy.context.object; o.name = name; o.scale = scale
    o.data.materials.append(material); return o

def cyl(name, loc, r, d, material, rot=(0, 0, 0), verts=24):
    bpy.ops.mesh.primitive_cylinder_add(radius=r, depth=d, vertices=verts, location=loc, rotation=rot)
    o = bpy.context.object; o.name = name; o.data.materials.append(material); return o

def light(name, typ, loc, energy, color=(1, 1, 1), target=(0, 0, 1), angle=0.7):
    data = bpy.data.lights.new(name, typ); data.energy = energy; data.color = color
    if typ == "SPOT":
        data.spot_size = angle; data.spot_blend = 0.6
    o = bpy.data.objects.new(name, data); o.location = loc
    scene.collection.objects.link(o)
    o.rotation_euler = (Vector(target) - Vector(loc)).to_track_quat("-Z", "Y").to_euler()
    return o

# ---------- exterior house (origin) ----------
box("ground", (0, 0, -0.05), (40, 40, 0.1), GROUND)
box("house", (0, 0, 2.6), (7, 6, 5.2), WALL)
# roof prism via rotated box pair
box("roofL", (-1.85, 0, 6.1), (4.3, 6.6, 0.18), ROOF, (0, math.radians(38), 0))
box("roofR", (1.85, 0, 6.1), (4.3, 6.6, 0.18), ROOF, (0, math.radians(-38), 0))
box("gable", (0, -2.95, 5.9), (5.4, 0.15, 1.7), WALL)
# porch
box("porch_roof", (0, -4.1, 3.1), (6.4, 2.4, 0.15), ROOF, (math.radians(8), 0, 0))
box("porch_floor", (0, -4.1, 0.25), (6.4, 2.4, 0.5), WOOD)
for x in (-2.9, -1, 1, 2.9):
    cyl("post", (x, -5.1, 1.7), 0.09, 2.9, WOOD)
box("door", (0, -3.05, 1.55), (1.1, 0.12, 2.6), WOOD)
# windows: lit warm downstairs, cold upstairs
for (x, z, m) in [(-2.2, 1.9, GLASS_LIT), (2.2, 1.9, GLASS_LIT),
                  (-2.2, 4.3, GLASS_MOON), (0, 4.3, DARK), (2.2, 4.3, GLASS_MOON)]:
    box("win", (x, -3.06, z), (0.95, 0.1, 1.5), m)
    box("winframe", (x, -3.02, z), (1.05, 0.06, 0.09), WOOD)
# moon + fog planes + dead trees
bpy.ops.mesh.primitive_uv_sphere_add(radius=2.2, location=(-16, 26, 17))
bpy.context.object.data.materials.append(MOON)
for i in range(7):
    box("fog", (random.uniform(-9, 9), random.uniform(-12, -5), random.uniform(0.3, 1.6)),
        (random.uniform(5, 10), 0.05, random.uniform(0.7, 1.4)), FOG)
for x in (-8.5, 8, -11):
    cyl("tree", (x, -6, 2.2), 0.22, 4.4, DARK)
    for j in range(4):
        cyl("branch", (x + random.uniform(-0.8, 0.8), -6, 3.6 + j * 0.5), 0.06, 1.8, DARK,
            (0, random.uniform(0.6, 1.2) * random.choice([-1, 1]), 0))
light("moonlight", "SUN", (-10, 8, 18), 1.1, (0.55, 0.68, 1.0), (0, 0, 2))
light("porchlamp", "POINT", (0, -4.6, 2.8), 60, (1, 0.66, 0.32), (0, -4, 1))

# ---------- interior sets (offset x=+40 rooms row) ----------
def room(cx, w=7, d=6, h=3.4):
    box("floor", (cx, 0, -0.05), (w, d, 0.1), WOOD)
    box("backwall", (cx, d / 2, h / 2), (w, 0.15, h), WALL_IN)
    box("sideL", (cx - w / 2, 0, h / 2), (0.15, d, h), WALL_IN)
    box("sideR", (cx + w / 2, 0, h / 2), (0.15, d, h), WALL_IN)
    box("ceil", (cx, 0, h), (w, d, 0.12), WALL_IN)

def bed(cx, cy, w=1.7, blanket=BLANKET):
    box("bedframe", (cx, cy, 0.35), (w, 2.6, 0.5), WOOD)
    box("mattress", (cx, cy, 0.68), (w - 0.1, 2.5, 0.22), SHEET)
    box("blanket", (cx, cy + 0.35, 0.82), (w - 0.06, 1.8, 0.14), blanket)
    box("pillow", (cx, cy - 0.95, 0.85), (w * 0.55, 0.55, 0.16), SHEET)
    box("headboard", (cx, cy - 1.32, 0.95), (w, 0.1, 1.5), WOOD)

def window_moon(cx, cy, cz):
    box("winmoon", (cx, cy, cz), (1.2, 0.08, 1.7), GLASS_MOON)
    box("mullV", (cx, cy - 0.03, cz), (0.07, 0.06, 1.7), WOOD)
    box("mullH", (cx, cy - 0.03, cz), (1.2, 0.06, 0.07), WOOD)

# hallway x=40
room(40, 3.2, 12, 3.2)
for i, z in enumerate((1.2, 2.0)):
    box("halldoor", (40 - 1.55, -2 + i * 3.4, 1.25), (0.1, 1.05, 2.5), WOOD)
    box("halldoor", (40 + 1.55, -0.4 + i * 3.4, 1.25), (0.1, 1.05, 2.5), WOOD)
light("halllamp", "POINT", (40, 3.5, 2.6), 25, (1, 0.7, 0.4), (40, 0, 1))

# master bedroom x=52
room(52); bed(52, 1.2, 1.9); window_moon(50.2, 2.92, 2.0)
light("bedmoon", "SPOT", (50.2, 2.6, 2.4), 220, (0.55, 0.7, 1), (52.6, -0.5, 0.4), 0.65)

# children room x=64: two small beds
room(64); bed(62.8, 1.2, 1.15); bed(65.4, 1.2, 1.15, mat("b2", (0.22, 0.14, 0.16)))
window_moon(64, 2.92, 2.0)
light("kidmoon", "SPOT", (64, 2.6, 2.4), 180, (0.55, 0.7, 1), (64, -0.5, 0.4), 0.8)

# guest room x=76 + axe leaning on wall
room(76); bed(76, 1.2, 1.6, mat("b3", (0.14, 0.18, 0.14))); window_moon(78, 2.92, 2.0)
light("guestmoon", "SPOT", (78, 2.6, 2.4), 200, (0.55, 0.7, 1), (75.4, -0.5, 0.4), 0.7)
axe = bpy.data.objects.new("Axe", None); axe.location = (74.1, 2.55, 0)
axe.rotation_euler = (math.radians(-16), 0, math.radians(6)); scene.collection.objects.link(axe)
handle = cyl("handle", (0, 0, 0), 0.035, 1.05, WOOD); handle.location = (0, 0, 0.52); handle.parent = axe
head = box("axehead", (0.14, 0, 0.95), (0.34, 0.05, 0.24), STEEL); head.parent = axe

# attic x=88: sloped roof, two cigarette embers
box("atticfloor", (88, 0, -0.05), (7, 6, 0.1), WOOD)
box("atticroofL", (86.2, 0, 1.9), (4.4, 6.2, 0.12), ROOF, (0, math.radians(40), 0))
box("atticroofR", (89.8, 0, 1.9), (4.4, 6.2, 0.12), ROOF, (0, math.radians(-40), 0))
box("atticwin", (88, 2.95, 1.5), (0.9, 0.08, 1.1), GLASS_MOON)
for dx in (-0.25, 0.3):
    cyl("cig", (88 + dx, -0.6, 0.06), 0.016, 0.22, SHEET, (math.radians(90), 0, dx))
    bpy.ops.mesh.primitive_uv_sphere_add(radius=0.03, location=(88 + dx, -0.72, 0.06))
    bpy.context.object.data.materials.append(EMBER)
light("atticmoon", "SPOT", (88, 2.7, 1.9), 130, (0.55, 0.7, 1), (88, -1, 0), 0.6)

# kitchen x=100: table, plate, bowl, covered mirror x=112
room(100)
box("table", (100, 0.6, 0.78), (2.2, 1.2, 0.09), WOOD)
for dx, dy in [(-1, -0.5), (1, -0.5), (-1, 0.5), (1, 0.5)]:
    cyl("leg", (100 + dx, 0.6 + dy, 0.38), 0.05, 0.76, WOOD)
cyl("plate", (99.6, 0.45, 0.86), 0.24, 0.035, SHEET)
cyl("bowl", (100.5, 0.75, 0.9), 0.19, 0.11, mat("bowlm", (0.3, 0.32, 0.36), rough=0.4, metal=0.4))
cyl("bloodywater", (100.5, 0.75, 0.94), 0.165, 0.02, mat("bw", (0.16, 0.02, 0.02), rough=0.15))
light("kitchenlamp", "POINT", (100, 0.4, 2.7), 40, (1, 0.72, 0.42), (100, 0.6, 0.8))
room(112)
box("mirrorframe", (112, 2.88, 1.8), (1.3, 0.09, 1.9), WOOD)
box("mirrorcloth", (112, 2.8, 1.78), (1.18, 0.07, 1.85), CLOTH, (math.radians(3), 0, math.radians(2)))
light("mirrorlamp", "POINT", (110.6, -1.4, 2.4), 30, (1, 0.75, 0.5), (112, 2.8, 1.6))

# staircase x=124
room(124, 4, 9, 4.4)
for i in range(11):
    box("step", (124, -3.4 + i * 0.62, 0.18 + i * 0.3), (2.4, 0.62, 0.14), WOOD)
light("stairmoon", "SPOT", (124, 3.8, 3.9), 160, (0.55, 0.7, 1), (124, -3, 0.2), 0.7)

# ---------- camera shots: (loc_start, loc_end, target) ----------
SHOTS = {
    1: ((-13, -17, 3.2), (-8.5, -12.5, 2.6), (0, 0, 3)),          # exterior dolly-in fog/moon
    2: ((3.5, -12, 1.8), (0.6, -6.2, 1.7), (0, -3.4, 1.8)),       # porch approach door
    3: ((40, -5.6, 1.7), (40, 1.8, 1.6), (40, 6, 1.4)),           # hallway push
    4: ((88, -3.4, 0.55), (88.1, -1.7, 0.42), (88, -0.6, 0.15)),  # attic cigarettes
    5: ((49.2, -3.6, 1.9), (50.6, -1.6, 1.55), (52, 1.2, 0.8)),   # master bedroom
    6: ((61.4, -3.6, 1.8), (62.6, -1.5, 1.45), (64.1, 1.2, 0.8)), # children beds
    7: ((73.4, -3.4, 1.8), (74.3, -0.9, 1.35), (75.6, 1.6, 0.9)), # guest room + axe side
    8: ((74.9, 0.9, 0.9), (74.45, 1.75, 0.85), (74.1, 2.6, 0.6)), # axe close-up
    9: ((110.4, -2.8, 1.8), (111.3, -0.4, 1.75), (112, 2.85, 1.8)),# covered mirror
    10: ((98.3, -2.6, 1.9), (99.3, -0.5, 1.45), (100.1, 0.65, 0.85)),# kitchen plate/bowl
    11: ((124, -4.6, 1.1), (124, -1.2, 1.9), (124, 3.4, 3.2)),    # staircase up
    12: ((9, -14, 4.5), (13.5, -17, 6.5), (0, 0, 3.2)),           # exterior pull-back final
}
cam_data = bpy.data.cameras.new("Camera"); cam_data.lens = 36
cam = bpy.data.objects.new("Camera", cam_data); scene.collection.objects.link(cam)
scene.camera = cam
a, b, tgt = SHOTS.get(SHOT, SHOTS[1])
for frame, loc in ((START, a), (END, b)):
    cam.location = loc
    cam.rotation_euler = (Vector(tgt) - Vector(loc)).to_track_quat("-Z", "Y").to_euler()
    cam.keyframe_insert("location", frame=frame)
    cam.keyframe_insert("rotation_euler", frame=frame)
if cam.animation_data and cam.animation_data.action:
    for fc in cam.animation_data.action.fcurves:
        for kp in fc.keyframe_points:
            kp.interpolation = "BEZIER"
print(f"VILLISCA SHOT {SHOT} frames {START}-{END} {W}x{H} objects={len(scene.objects)}")
