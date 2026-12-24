"""Models Piko, the penguin, and renders every mood in every coat as a transparent PNG.

  Blender -b --factory-startup --python-exit-code 1 -P scripts/render-piko.py -- OUT_DIR full|head SIZE SAMPLES [coat ...]

`head` is the head and shoulders, for places as small as the Dynamic Island.
"""
import math
import sys

import bpy
from mathutils import Matrix, Vector

out, view, size, samples, *only = sys.argv[sys.argv.index("--") + 1:]
COATS = {"white": "86A9D2", "babyPink": "F2AFC0", "butterYellow": "F5CE6E", "coolIndigo": "5C68BD"}
# Flipper angle, body tilt, eye style, eye height, glance to the side, beak opening.
MOODS = {
    "rest": (26, 0, "open", .115, 0, 0), "blink": (26, 0, "shut", 0, 0, 0),
    "listening": (44, 0, "open", .14, 0, .02), "thinking": (20, -7, "open", .11, .05, 0),
    "done": (142, 0, "happy", 0, 0, .035), "sleepy": (14, 4, "shut", 0, 0, 0),
}


def rgb(code):
    values = [int(code[i:i + 2], 16) / 255 for i in (0, 2, 4)]
    return tuple(v / 12.92 if v <= .04045 else ((v + .055) / 1.055) ** 2.4 for v in values) + (1,)


def material(name, color, roughness=.5, soft=0.0, shine=0.0, light=0.0):
    made = bpy.data.materials.new(name)
    made.use_nodes = True
    shader = made.node_tree.nodes["Principled BSDF"]
    shader.inputs["Base Color"].default_value = rgb(color)
    shader.inputs["Roughness"].default_value = roughness
    shader.inputs["Subsurface Weight"].default_value = soft
    shader.inputs["Subsurface Radius"].default_value = (1, .75, .6)
    shader.inputs["Subsurface Scale"].default_value = .12
    shader.inputs["Coat Weight"].default_value = shine
    shader.inputs["Coat Roughness"].default_value = .15
    shader.inputs["Emission Color"].default_value = rgb(color)
    shader.inputs["Emission Strength"].default_value = light
    return made


def ball(location, scale, paint, rotation=(0, 0, 0)):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=64, ring_count=32, location=location, rotation=rotation)
    made = bpy.context.object
    made.scale = scale
    made.data.materials.append(paint)
    bpy.ops.object.shade_smooth()
    return made


def smooth(x):
    x = max(0, min(1, x))
    return x * x * (3 - 2 * x)


def make_body(angle, paint):
    """Body, head, tail and flippers melted into one soft shape. `angle` swings the flippers up."""
    parts = [ball((0, 0, .86), (.95, .84, .82), paint), ball((0, 0, 1.42), (.8, .74, .72), paint),
             ball((0, .72, .3), (.2, .3, .14), paint, (math.radians(25), 0, 0))]
    for side in (-1, 1):
        shoulder = Vector((side * .74, -.05, 1.28))
        swing = math.radians(angle)
        reach = Vector((side * math.sin(swing), 0, -math.cos(swing))) * .38
        parts.append(ball(shoulder + reach, (.15, .26, .42), paint, (0, -side * swing, 0)))
    bpy.ops.object.select_all(action="DESELECT")
    for part in parts:
        part.select_set(True)
    bpy.context.view_layer.objects.active = parts[0]
    bpy.ops.object.join()
    body = bpy.context.object
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    melt = body.modifiers.new("melt", "REMESH")
    melt.mode, melt.voxel_size, melt.use_smooth_shade = "VOXEL", .03, True
    soften = body.modifiers.new("soften", "SMOOTH")
    soften.factor, soften.iterations = .5, 12
    refine = body.modifiers.new("refine", "SUBSURF")
    refine.levels = refine.render_levels = 1
    for modifier in list(body.modifiers):
        bpy.ops.object.modifier_apply(modifier=modifier.name)
    bpy.ops.object.shade_smooth()
    # How pale each point is: two circles around the eyes and one big belly, on the front only.
    pale = body.data.color_attributes.new("pale", "FLOAT_COLOR", "POINT")
    for vertex in body.data.vertices:
        x, y, z = vertex.co
        edge = min(math.hypot(abs(x) - .27, z - 1.42) / .40, math.hypot(x / .70, (z - .72) / .66))
        amount = smooth((1 - edge) / .07 + .5) if y < 0 and abs(x) < .8 else 0
        pale.data[vertex.index].color = (amount, amount, amount, 1)
    return body


def surface(body, x, z):
    hit, point, normal, _ = body.ray_cast(Vector((x, -10, z)), Vector((0, 1, 0)))
    assert hit, (x, z)
    return point, normal


def stick(body, x, z, scale, paint, sink):
    point, normal = surface(body, x, z)
    made = ball(point - normal * sink, scale, paint)
    made.rotation_mode = "QUATERNION"
    made.rotation_quaternion = normal.to_track_quat("-Y", "Z")
    return made


def line(body, x, z, width, bend, paint):
    """A shut eye: a curve on the face. Positive `bend` arches it up, like a smile in the eyes."""
    curve = bpy.data.curves.new("eye", "CURVE")
    curve.dimensions, curve.bevel_depth, curve.bevel_resolution, curve.use_fill_caps = "3D", .03, 6, True
    points = curve.splines.new("POLY")
    points.points.add(20)
    for index in range(21):
        t = index / 10 - 1
        point, normal = surface(body, x + t * width, z + bend * (1 - t * t))
        points.points[index].co = (*(point + normal * .006), 1)
    made = bpy.data.objects.new("eye", curve)
    bpy.context.scene.collection.objects.link(made)
    curve.materials.append(paint)
    return made


bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
coat = material("coat", "FFFFFF", .55, .25)
tree = coat.node_tree
mask = tree.nodes.new("ShaderNodeVertexColor")
mask.layer_name = "pale"
mix = tree.nodes.new("ShaderNodeMix")
mix.data_type = "RGBA"
mix.inputs[7].default_value = rgb("FFFFFF")
tree.links.new(mask.outputs[0], mix.inputs[0])
tree.links.new(mix.outputs[2], tree.nodes["Principled BSDF"].inputs["Base Color"])
ink = material("ink", "17171C", .12, shine=1)
glint = material("glint", "FFFFFF", .2, light=1.2)
orange = material("orange", "FFB45E", .4, .3, .3)
blush = material("blush", "FFB3A8", .7, .2)

for place, energy, width, color in (((-4, -5, 6), 560, 4, "FFF1E0"), ((5, -4, 3), 190, 5, "D9E6FF"),
                                    ((2, 5, 5), 380, 3, "FFFFFF")):
    light = bpy.data.lights.new("light", "AREA")
    light.energy, light.size, light.color = energy, width, rgb(color)[:3]
    lamp = bpy.data.objects.new("light", light)
    scene.collection.objects.link(lamp)
    lamp.location = place
    lamp.rotation_euler = (Vector((0, 0, 1)) - Vector(place)).to_track_quat("-Z", "Y").to_euler()
world = bpy.data.worlds.new("world")
scene.world = world
world.use_nodes = True
world.node_tree.nodes["Background"].inputs[0].default_value = rgb("EEF3F8")
world.node_tree.nodes["Background"].inputs[1].default_value = .7
camera = bpy.data.cameras.new("camera")
camera.type, camera.ortho_scale = "ORTHO", 2.72 if view == "full" else 1.9
eye = bpy.data.objects.new("camera", camera)
scene.collection.objects.link(eye)
middle = 1.06 if view == "full" else 1.4
eye.location = (0, -8, middle + .94)
eye.rotation_euler = (Vector((0, 0, middle)) - eye.location).to_track_quat("-Z", "Y").to_euler()
scene.camera = eye
scene.render.engine = "CYCLES"
scene.cycles.samples, scene.cycles.use_denoising = int(samples), True
devices = bpy.context.preferences.addons["cycles"].preferences
devices.compute_device_type = "METAL"
devices.get_devices()
for device in devices.devices:
    device.use = True
scene.cycles.device = "GPU"
scene.render.film_transparent = True
scene.render.resolution_x = scene.render.resolution_y = int(size)
scene.render.image_settings.color_mode = "RGBA"
scene.view_settings.view_transform, scene.view_settings.exposure = "AgX", .2
scene.view_settings.look = "AgX - Medium High Contrast"

fixed = set(scene.objects)
for mood, (angle, tilt, style, height, glance, gape) in MOODS.items():
    for old in set(scene.objects) - fixed:
        bpy.data.objects.remove(old)
    body = make_body(angle if view == "full" else 8, coat)
    for side in (-1, 1):
        x, z = side * .25 + glance, 1.46 + glance * .6
        if style == "open":
            stick(body, x, z, (.08, .05, height), ink, .0175)
            point, normal = surface(body, x - .022, z + height * .38)
            ball(point + normal * .031, (.017,) * 3, glint)
        else:
            line(body, x, z - .02, .085, .07 if style == "happy" else -.025, ink)
        stick(body, side * .44, 1.28, (.09, .02, .06), blush, .008)
        ball((side * .38, -.38, .1), (.25, .36, .1), orange, (0, 0, side * .25))
    point, _ = surface(body, 0, 1.3)
    for lift, shape in ((.02 + gape, (.115, .12, .05)), (-.03 - gape, (.085, .085, .035))):
        ball((0, point.y - .03, 1.3 + lift), shape, orange)
    lean = Matrix.Rotation(math.radians(tilt), 4, "Y")
    for part in set(scene.objects) - fixed:
        bpy.context.view_layer.update()
        part.matrix_world = lean @ part.matrix_world
    for name, color in COATS.items():
        if only and name not in only:
            continue
        mix.inputs[6].default_value = rgb(color)
        scene.render.filepath = f"{out}/{name}-{mood}.png"
        bpy.ops.render.render(write_still=True)
