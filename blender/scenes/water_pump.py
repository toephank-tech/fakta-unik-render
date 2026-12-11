"""First Blender animation: how a centrifugal water pump works.
Vertical 720x1280, 30 fps. Impeller spins, water is flung outward.
Args after '--': start_frame end_frame width height
"""
import bpy
import math
import sys
from mathutils import Vector

argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
START = int(argv[0]) if len(argv) > 0 else 1
END = int(argv[1]) if len(argv) > 1 else 240
W = int(argv[2]) if len(argv) > 2 else 720
H = int(argv[3]) if len(argv) > 3 else 1280

# ---------- clean scene ----------
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene

# ---------- render settings ----------
try:
    scene.render.engine = "BLENDER_EEVEE_NEXT"
except Exception:
    scene.render.engine = "BLENDER_EEVEE"
scene.eevee.taa_render_samples = 32
scene.render.resolution_x = W
scene.render.resolution_y = H
scene.render.resolution_percentage = 100
scene.render.fps = 30
scene.frame_start = START
scene.frame_end = END
scene.render.image_settings.file_format = "PNG"
scene.view_settings.view_transform = "Standard"

# ---------- world ----------
world = bpy.data.worlds.new("World")
scene.world = world
world.use_nodes = True
bg = world.node_tree.nodes["Background"]
bg.inputs[0].default_value = (0.012, 0.03, 0.07, 1.0)
bg.inputs[1].default_value = 1.0

# ---------- materials ----------
def mat(name, color, metallic=0.0, roughness=0.4, alpha=1.0, emission=None, e_strength=1.0):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    bsdf = m.node_tree.nodes["Principled BSDF"]
    bsdf.inputs["Base Color"].default_value = (*color, 1.0)
    bsdf.inputs["Metallic"].default_value = metallic
    bsdf.inputs["Roughness"].default_value = roughness
    if alpha < 1.0:
        bsdf.inputs["Alpha"].default_value = alpha
        m.surface_render_method = "BLENDED"
    if emission:
        bsdf.inputs["Emission Color"].default_value = (*emission, 1.0)
        bsdf.inputs["Emission Strength"].default_value = e_strength
    return m

STEEL = mat("steel", (0.62, 0.66, 0.72), metallic=0.9, roughness=0.28)
DARK_STEEL = mat("dark_steel", (0.16, 0.19, 0.24), metallic=0.85, roughness=0.35)
ORANGE = mat("impeller_orange", (0.95, 0.42, 0.08), metallic=0.35, roughness=0.32)
GLASS = mat("glass", (0.55, 0.8, 1.0), metallic=0.0, roughness=0.08, alpha=0.16)
WATER = mat("water", (0.05, 0.45, 0.95), roughness=0.15, alpha=0.75,
            emission=(0.0, 0.25, 0.7), e_strength=0.55)
DROP = mat("droplet", (0.25, 0.65, 1.0), roughness=0.1,
           emission=(0.05, 0.35, 0.9), e_strength=0.9)
FLOOR = mat("floor", (0.05, 0.08, 0.14), roughness=0.6)
WHITE = mat("title", (1, 1, 1), emission=(1, 1, 1), e_strength=1.4)

def link(obj, material=None, parent=None):
    if material:
        obj.data.materials.append(material)
    if parent:
        obj.parent = parent
    return obj

def empty(name, loc=(0, 0, 0)):
    e = bpy.data.objects.new(name, None)
    e.location = loc
    scene.collection.objects.link(e)
    return e

# ---------- floor ----------
bpy.ops.mesh.primitive_circle_add(radius=7, fill_type="NGON", location=(0, 0, -2.6))
link(bpy.context.object, FLOOR)

# Pump axis = Y (faces camera). Centre at origin, raised a bit.
CZ = 0.2

# ---------- housing (volute) ----------
bpy.ops.mesh.primitive_torus_add(major_radius=1.85, minor_radius=0.52,
                                 major_segments=64, minor_segments=24,
                                 location=(0, 0.25, CZ), rotation=(math.radians(90), 0, 0))
link(bpy.context.object, DARK_STEEL)

# back plate
bpy.ops.mesh.primitive_cylinder_add(radius=2.05, depth=0.22, vertices=64,
                                    location=(0, 0.62, CZ), rotation=(math.radians(90), 0, 0))
link(bpy.context.object, DARK_STEEL)

# transparent front cover so the impeller is visible
bpy.ops.mesh.primitive_cylinder_add(radius=1.95, depth=0.1, vertices=64,
                                    location=(0, -0.42, CZ), rotation=(math.radians(90), 0, 0))
link(bpy.context.object, GLASS)

# front ring bolts
for i in range(10):
    a = i / 10 * math.tau
    bpy.ops.mesh.primitive_cylinder_add(
        radius=0.09, depth=0.16, vertices=6,
        location=(1.95 * math.cos(a), -0.5, CZ + 1.95 * math.sin(a)),
        rotation=(math.radians(90), 0, 0))
    link(bpy.context.object, STEEL)

# inlet pipe (front centre, water comes in here)
bpy.ops.mesh.primitive_cylinder_add(radius=0.52, depth=1.1, vertices=48,
                                    location=(0, -1.0, CZ), rotation=(math.radians(90), 0, 0))
link(bpy.context.object, STEEL)
bpy.ops.mesh.primitive_torus_add(major_radius=0.52, minor_radius=0.09,
                                 major_segments=48, minor_segments=12,
                                 location=(0, -1.55, CZ), rotation=(math.radians(90), 0, 0))
link(bpy.context.object, ORANGE)

# outlet pipe (top, water is flung out here)
bpy.ops.mesh.primitive_cylinder_add(radius=0.44, depth=1.7, vertices=48,
                                    location=(1.55, 0.25, CZ + 2.35))
link(bpy.context.object, STEEL)
bpy.ops.mesh.primitive_torus_add(major_radius=0.44, minor_radius=0.08,
                                 major_segments=48, minor_segments=12,
                                 location=(1.55, 0.25, CZ + 3.2))
link(bpy.context.object, ORANGE)

# motor behind
bpy.ops.mesh.primitive_cylinder_add(radius=1.05, depth=1.5, vertices=48,
                                    location=(0, 1.55, CZ), rotation=(math.radians(90), 0, 0))
link(bpy.context.object, mat("motor_blue", (0.08, 0.28, 0.62), metallic=0.5, roughness=0.35))
for i in range(12):  # cooling fins
    a = i / 12 * math.tau
    bpy.ops.mesh.primitive_cube_add(size=1, location=(1.08 * math.cos(a), 1.55, CZ + 1.08 * math.sin(a)))
    fin = bpy.context.object
    fin.scale = (0.06, 0.7, 0.16)
    fin.rotation_euler = (0, -a, 0)
    link(fin, DARK_STEEL)

# base feet
for x in (-1.3, 1.3):
    bpy.ops.mesh.primitive_cube_add(size=1, location=(x, 0.4, CZ - 2.35))
    foot = bpy.context.object
    foot.scale = (0.35, 0.8, 0.28)
    link(foot, DARK_STEEL)

# ---------- impeller (spins) ----------
impeller = empty("Impeller", (0, 0, CZ))
bpy.ops.mesh.primitive_cylinder_add(radius=0.42, depth=0.55, vertices=48,
                                    location=(0, 0, 0), rotation=(math.radians(90), 0, 0))
link(bpy.context.object, ORANGE, impeller)
bpy.ops.mesh.primitive_cylinder_add(radius=1.62, depth=0.14, vertices=64,
                                    location=(0, 0.34, 0), rotation=(math.radians(90), 0, 0))
link(bpy.context.object, ORANGE, impeller)  # back shroud
bpy.ops.mesh.primitive_torus_add(major_radius=1.5, minor_radius=0.13,
                                 major_segments=64, minor_segments=12,
                                 location=(0, -0.3, 0), rotation=(math.radians(90), 0, 0))
link(bpy.context.object, ORANGE, impeller)  # front shroud ring

for i in range(7):  # curved-looking blades: tilted boxes
    a = i / 7 * math.tau
    bpy.ops.mesh.primitive_cube_add(size=1, location=(0.95 * math.cos(a), 0, 0.95 * math.sin(a)))
    blade = bpy.context.object
    blade.scale = (0.62, 0.3, 0.07)
    blade.rotation_euler = (0, -a + math.radians(38), 0)
    link(blade, ORANGE, impeller)

# shaft
bpy.ops.mesh.primitive_cylinder_add(radius=0.17, depth=1.6, vertices=32,
                                    location=(0, 0.9, 0), rotation=(math.radians(90), 0, 0))
link(bpy.context.object, STEEL, impeller)

# ---------- water inside housing ----------
water_ring = empty("WaterRing", (0, 0, CZ))
bpy.ops.mesh.primitive_torus_add(major_radius=1.78, minor_radius=0.3,
                                 major_segments=64, minor_segments=16,
                                 location=(0, 0.1, 0), rotation=(math.radians(90), 0, 0))
link(bpy.context.object, WATER, water_ring)

drops = empty("Droplets", (0, 0, CZ))
import random
random.seed(7)
for i in range(90):
    a = random.uniform(0, math.tau)
    r = random.uniform(0.55, 1.85)
    bpy.ops.mesh.primitive_ico_sphere_add(
        radius=random.uniform(0.045, 0.1), subdivisions=2,
        location=(r * math.cos(a), random.uniform(-0.25, 0.3), r * math.sin(a)))
    link(bpy.context.object, DROP, drops)

# ---------- title ----------
bpy.ops.object.text_add(location=(0, -0.6, CZ + 3.95), rotation=(math.radians(90), 0, 0))
title = bpy.context.object
title.data.body = "HOW A WATER\nPUMP WORKS"
title.data.align_x = "CENTER"
title.data.align_y = "CENTER"
title.data.size = 0.62
title.data.extrude = 0.03
link(title, WHITE)

# ---------- lights ----------
def light(name, ltype, loc, energy, color=(1, 1, 1), size=4):
    data = bpy.data.lights.new(name, ltype)
    data.energy = energy
    data.color = color
    if ltype == "AREA":
        data.shape = "DISK"
        data.size = size
    obj = bpy.data.objects.new(name, data)
    obj.location = loc
    scene.collection.objects.link(obj)
    direction = Vector((0, 0, CZ)) - Vector(loc)
    obj.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()
    return obj

light("Key", "AREA", (-5, -7, 6), 900, size=6)
light("Fill", "AREA", (6, -6, 1), 350, color=(0.7, 0.85, 1.0), size=5)
light("Rim", "POINT", (0, 4, 5), 600, color=(0.3, 0.6, 1.0))

# ---------- camera ----------
cam_data = bpy.data.cameras.new("Camera")
cam = bpy.data.objects.new("Camera", cam_data)
scene.collection.objects.link(cam)
scene.camera = cam
cam_data.lens = 42

def aim_camera(loc, target=(0, 0, CZ + 0.55)):
    cam.location = loc
    direction = Vector(target) - Vector(loc)
    cam.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()

# ---------- animation ----------
FRAMES = END - START + 1
# impeller: ease-in spin-up, then 1 rev/sec
impeller.rotation_euler = (0, 0, 0)
impeller.keyframe_insert("rotation_euler", frame=START)
impeller.rotation_euler = (0, math.tau * 0.6, 0)
impeller.keyframe_insert("rotation_euler", frame=START + 45)
impeller.rotation_euler = (0, math.tau * (0.6 + (FRAMES - 45) / 30.0), 0)
impeller.keyframe_insert("rotation_euler", frame=END)

water_ring.rotation_euler = (0, 0, 0)
water_ring.keyframe_insert("rotation_euler", frame=START)
water_ring.rotation_euler = (0, math.tau * (FRAMES / 30.0) * 0.55, 0)
water_ring.keyframe_insert("rotation_euler", frame=END)

drops.rotation_euler = (0, 0, 0)
drops.keyframe_insert("rotation_euler", frame=START)
drops.rotation_euler = (0, math.tau * (FRAMES / 30.0) * 0.8, 0)
drops.keyframe_insert("rotation_euler", frame=END)

# camera slow push-in + slight orbit
aim_camera((-2.6, -11.5, 2.2))
cam.keyframe_insert("location", frame=START)
cam.keyframe_insert("rotation_euler", frame=START)
aim_camera((1.8, -9.2, 1.4))
cam.keyframe_insert("location", frame=END)
cam.keyframe_insert("rotation_euler", frame=END)

# linear spin (no ease on rotation curves except spin-up segment is fine)
for obj in (impeller, water_ring, drops):
    if obj.animation_data and obj.animation_data.action:
        for fc in obj.animation_data.action.fcurves:
            for kp in fc.keyframe_points:
                kp.interpolation = "LINEAR"

print(f"SCENE OK frames {START}-{END} {W}x{H} objects={len(scene.objects)}")
