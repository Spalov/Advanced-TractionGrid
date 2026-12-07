"""Original source-unit models, Blender source scene and Valve SMD/QC export.

Run with Blender in background mode. See assets/atgis/compile.ps1.
Geometry uses +X toward the door, Y along the wall and Z upward.
"""

from pathlib import Path
import argparse
import json
import math
import sys

import bpy
from mathutils import Vector


PALETTE = {
    "shell": (.42,.46,.47), "door": (.61,.64,.63), "trim": (.17,.20,.21),
    "zinc": (.70,.73,.71), "glass": (.065,.17,.21), "rubber": (.05,.057,.061),
    "copper": (.63,.27,.115), "porcelain": (.77,.69,.51), "umber": (.24,.17,.13),
    "safety": (.97,.64,.031), "lens": (.025,.16,.10), "slate": (.31,.35,.38),
    "cable_red": (.25,.059,.040), "painted_mark": (.86,.88,.79),
    "label": (.068,.11,.13), "clamp": (.36,.41,.39),
}
MODELS = ("feed_cabinet","switch_cabinet","splice","insulator","cable_set")
M = {}


def configure_materials(texture_dir):
    finish_texture = bpy.data.images.load(str(texture_dir / "atgis_finish.tga"))
    finish_texture.pack()
    for index, (name, color) in enumerate(PALETTE.items()):
        material = bpy.data.materials.new(name)
        material["tile"] = index
        material.diffuse_color = (*color,1)
        material.use_nodes = True
        bsdf = material.node_tree.nodes.get("Principled BSDF")
        bsdf.inputs["Base Color"].default_value = (*color, 1)
        bsdf.inputs["Metallic"].default_value = .74 if name in ("zinc","copper","clamp") else .16
        bsdf.inputs["Roughness"].default_value = .16 if name in ("glass","lens") else .48
        if name in ("shell", "door"):
            nodes = material.node_tree.nodes
            links = material.node_tree.links
            uv = nodes.new("ShaderNodeTexCoord")
            mapping = nodes.new("ShaderNodeMapping")
            mapping.inputs["Scale"].default_value = (.23, .23, 1)
            mapping.inputs["Location"].default_value = ((index % 4 + .04) / 4, (3 - index // 4 + .04) / 4, 0)
            tex = nodes.new("ShaderNodeTexImage")
            tex.image = finish_texture
            links.new(uv.outputs["UV"], mapping.inputs["Vector"])
            links.new(mapping.outputs["Vector"], tex.inputs["Vector"])
            links.new(tex.outputs["Color"], bsdf.inputs["Base Color"])
        M[name] = material
    mat = bpy.data.materials.new("ATGIS warning placard")
    mat["placard"] = True
    mat.use_nodes = True
    tex = mat.node_tree.nodes.new("ShaderNodeTexImage")
    tex.image = bpy.data.images.load(str(texture_dir / "atgis_sign.tga"))
    tex.image.pack()
    mat.node_tree.links.new(tex.outputs["Color"], mat.node_tree.nodes["Principled BSDF"].inputs["Base Color"])
    M["sign"] = mat


def finish(object_, name, material, collection):
    object_.name = name
    for owner in list(object_.users_collection):
        owner.objects.unlink(object_)
    collection.objects.link(object_)
    object_.data.materials.append(M[material])
    return object_


def box(name, centre, dimensions, material, collection, bevel=0):
    bpy.ops.mesh.primitive_cube_add(size=2,location=centre)
    obj = finish(bpy.context.object,name,material,collection)
    obj.dimensions = dimensions
    bpy.ops.object.transform_apply(location=False,rotation=False,scale=True)
    if material in ("shell", "door"):
        uv = obj.data.uv_layers.active.data
        for poly in obj.data.polygons:
            axis = max(range(3), key=lambda i: abs(poly.normal[i]))
            a,b = ((1,2),(0,2),(0,1))[axis]
            for index in poly.loop_indices:
                point = obj.data.vertices[obj.data.loops[index].vertex_index].co
                uv[index].uv = (point[a] / dimensions[a] + .5, point[b] / dimensions[b] + .5)
    if bevel:
        mod = obj.modifiers.new("Pressed edge radii","BEVEL")
        mod.width,mod.segments = bevel,2
        normal = obj.modifiers.new("Face weighted normals","WEIGHTED_NORMAL")
        normal.keep_sharp = True
    return obj


def cylinder(name, point, radius, length, material, collection, axis="z", sides=12):
    rotation = (0,math.pi/2,0) if axis=="x" else (math.pi/2,0,0) if axis=="y" else (0,0,0)
    bpy.ops.mesh.primitive_cylinder_add(vertices=sides, radius=radius, depth=length,
                                        location=point, rotation=rotation)
    obj = finish(bpy.context.object,name,material,collection)
    for face in obj.data.polygons:
        face.use_smooth = len(face.vertices)==4
    return obj


def placard(collection, x, y, z, width, height):
    mesh = bpy.data.meshes.new("AO GRES placard UV")
    mesh.from_pydata([(x,y-width/2,z-height/2),(x,y+width/2,z-height/2),
                      (x,y+width/2,z+height/2),(x,y-width/2,z+height/2)], [], [(0,1,2,3)])
    uv = mesh.uv_layers.new()
    for index, coord in enumerate(((0,0),(1,0),(1,1),(0,1))):
        uv.data[index].uv = coord
    obj = bpy.data.objects.new("AO GRES electrical warning placard",mesh)
    collection.objects.link(obj)
    mesh.materials.append(M["sign"])


def cabinet(collection, *, switch=False, simplified=False):
    depth,width,height = (28,50,76) if switch else (23,38,68)
    x = depth/2
    box("Welded enclosure",(0,0,height/2+2),(depth,width,height-4),"shell",collection,1.15)
    box("Recessed toe kick",(0,0,3),(depth-3,width-1,6),"trim",collection,.4)
    box("Folded drip cap",(0,0,height-1),(depth+1.8,width+1.8,2.3),"slate",collection,.42)
    box("Cable access sill",(x+.25,0,8),(1.6,width-3,6),"trim",collection,.3)
    door_width = width/2-1.8 if switch else width-2.8
    for y in ((-width/4,width/4) if switch else (0,)):
        box("Door perimeter gasket",(x+.36,y,height/2+3),(1.2,door_width+.4,height-13),"rubber",collection,.32)
        box("Pressed door",(x+1.05,y,height/2+3),(1.45,door_width,height-13.5),"door",collection,.78)
        for z in ((18,height-16) if not simplified else (height-16,)):
            hy=y-door_width/2+.65
            box("Hinge leaf",(x+1.85,hy,z),(1,2.4,5.5),"slate",collection,.18)
            if not simplified:
                cylinder("Hinge pin",(x+2.36,hy-.78,z),.6,6,"zinc",collection,sides=8)
        hy=y+door_width/2-2.85
        box("Latch backplate",(x+1.93,hy,height*.58),(.71,2.3,8.2),"trim",collection,.25)
        box("Turn latch",(x+2.51,hy,height*.58),(1.1,1.05,5.4),"zinc",collection,.26)
        if not simplified:
            cylinder("Key cylinder",(x+2.36,hy,height*.58-2.7),.56,.6,"rubber",collection,"x",10)

    wy=-width/4 if switch else 0
    wz=58 if switch else 53
    window_width=16 if switch else 23
    box("Inspection window, molded frame",(x+2,wy,wz),(1.35,window_width,12),"trim",collection,.65)
    box("Recessed tinted glass",(x+2.68,wy,wz),(.15,window_width-1.5,10.25),"glass",collection,.39)
    if switch:
        y=width/4
        box("Breaker interlock panel",(x+2,y,56),(1.1,16,11),"slate",collection,.4)
        for index, color in enumerate(("safety","lens","cable_red")):
            cylinder("Breaker push button",(x+2.85,y-4+4*index,57),.94,.8,color,collection,"x",12)
        box("Mechanical status window",(x+2.65,y,52.5),(.28,8,1.6),"label",collection,.12)
        box("Mechanical status marking",(x+2.85,y-.8,52.5),(.18,2.6,.55),"painted_mark",collection,.09)

    plate_y=-width/4 if switch else -1.7
    plate_z=42 if switch else 36
    plate_w=20.6 if switch else 25.8
    box("Riveted placard plate",(x+1.97,plate_y,plate_z),(.55,plate_w+.7,13.8),"zinc",collection,.21)
    placard(collection,x+2.26,plate_y,plate_z,plate_w,13)
    if not simplified:
        for dy in (-plate_w/2,plate_w/2):
            for dz in (-6.55,6.55):
                cylinder("Placard rivet",(x+2.34,plate_y+dy,plate_z+dz),.29,.2,"clamp",collection,"x",8)
    # Number and voltage are drawn on this plate by the game entity.
    tag_y=width/4 if switch else -1.5
    tag_z=35 if switch else 23
    box("Replaceable cabinet number plate",(x+2.05,tag_y,tag_z),(.85,13,7),"label",collection,.35)
    lamp_y=width/4 if switch else 0
    lamp_z=68 if switch else 62
    cylinder("Lamp bezel",(x+2.13,lamp_y,lamp_z),1.42,1.18,"zinc",collection,"x",16)
    cylinder("Indicator lens",(x+2.85,lamp_y,lamp_z),.95,.65,"lens",collection,"x",14)

    for side in (-1,1):
        if not simplified:
            for z in (47,49,51,53,55,57,59):
                box("Stamped side louver",(-2,side*(width/2+.15),z),(10,.8,.73),"trim",collection,.18)
            for z in (14,41,65 if switch else 60):
                cylinder("Side panel fastener",(-x+2,side*(width/2+.43),z),.44,.52,"zinc",collection,"y",8)
            for y in (-width/2+3.5,width/2-3.5):
                box("Floor mounting heel",(side*(depth/2-3),y,1.1),(7,4,1.8),"slate",collection,.25)
                cylinder("Floor anchor bolt",(side*(depth/2-.75),y,2.0),.65,.85,"zinc",collection,sides=8)
        box("Rear mounting angle",(-x+.2,side*(width/2-.6),height/2),(1.5,2.4,height-9),"slate",collection,.24)
        for z in ((height*.27, height*.75) if not simplified else (height*.75,)):
            y = side * (width/2-.65)
            box("Wall fixing plate",(-x-6,y,z),(1,5.3,8.6),"zinc",collection,.24)
            box("Wall bracket stand-off",(-x-3.1,y-side*.85,z),(5.9,2.8,2.2),"clamp",collection,.26)
            for dz in (-2.7,2.7):
                cylinder("Wall anchor washer",(-x-5.41,y,z+dz),.85,.35,"slate",collection,"x",10)
                cylinder("Wall anchor head",(-x-5.03,y,z+dz),.57,.6,"zinc",collection,"x",6)
    for y in (-4,0,4):
        cylinder("Cable gland nut",(x-3.8,y,6.7),1.8,2.25,"zinc",collection,sides=6)
        cylinder("Cable grip",(x-3.8,y,4.95),1.18,2,"rubber",collection,sides=12)
    return (depth,width,height)


def splice(collection):
    cylinder("Heat-shrink splice barrel",(0,0,0),2.05,9.1,"rubber",collection,"x",16)
    for direction in (-1,1):
        side=direction*1
        cylinder("Sealed collar",(side*4.5,0,0),1.8,1.55,"umber",collection,"x",16)
        cylinder("Sleeve end",(side*5.37,0,0),1.33,1.6,"rubber",collection,"x",16)
        cylinder("Metal ferrule",(side*6.55,0,0),1.37,.65,"zinc",collection,"x",14)
        cylinder("Copper insert",(side*7.1,0,0),.86,1.05,"copper",collection,"x",12)
        for i in range(3):
            cylinder("Sealing rib",(side*(2.8+i*.57),0,0),2.17,.2,"trim",collection,"x",16)
    cylinder("Identification band",(0,0,0),2.10,.93,"safety",collection,"x",16)


def insulator(collection):
    box("Galvanized foot",(0,0,.7),(8.1,6,1.4),"clamp",collection,.38)
    for x in (-2.9,2.9):
        cylinder("Anchor stud",(x,0,1.7),.73,1.5,"zinc",collection,sides=8)
    cylinder("Ceramic core",(0,0,3.7),1.35,4.9,"porcelain",collection,sides=16)
    for z in (2.4,3.7,5.0):
        cylinder("Porcelain shed",(0,0,z),2.27,.53,"porcelain",collection,sides=16)
    cylinder("Steel cap",(0,0,6.1),1.37,.7,"clamp",collection,sides=12)
    box("Cable saddle",(.2,0,6.7),(4.2,2.45,.86),"zinc",collection,.37)
    for x in (-1.35,1.35):
        cylinder("Saddle bolt",(x,0,7.2),.36,.53,"clamp",collection,sides=8)


def tube(name, collection, points, radius, material, sides=10):
    verts, faces = [], []
    for i, point in enumerate(points):
        direction = (points[min(i+1,len(points)-1)]-points[max(0,i-1)]).normalized()
        side = direction.cross(Vector((0,0,1))).normalized()
        up = side.cross(direction).normalized()
        for j in range(sides):
            theta = math.tau*j/sides
            verts.append(point+radius*(math.cos(theta)*side+math.sin(theta)*up))
    for i in range(len(points)-1):
        for j in range(sides):
            a = i*sides+j
            b = i*sides+(j+1)%sides
            faces.append((a,a+sides,b+sides,b))
    faces.extend((tuple(range(sides)), tuple(range(len(verts)-1,len(verts)-sides-1,-1))))
    mesh=bpy.data.meshes.new(name)
    mesh.from_pydata(verts,[],faces)
    obj=bpy.data.objects.new(name,mesh)
    collection.objects.link(obj)
    mesh.materials.append(M[material])
    for face in mesh.polygons:
        face.use_smooth=True


def cable_set(collection):
    for y, material in ((-3,"rubber"),(0,"cable_red"),(3,"rubber")):
        points = [Vector((-23 + 46*t, y + 8*math.sin(t*math.pi/2),
                          2.3+3*math.sin(math.pi*t)**2)) for t in (i/20 for i in range(21))]
        tube("Flexible insulated feeder",collection,points,1.15,material)
        for x, dy, z in ((-24,y,2.3),(24,y+8,2.3)):
            cylinder("Protective cable end",(x,dy,z),1.29,2.5,"zinc",collection,"x",12)
    for x,y,z in ((-14,2.2,2.5),(12,7.4,4.9)):
        box("Cable bundle cleat",(x,y,z-1.6),(3.5,11.2,1.1),"clamp",collection,.25)
        box("Cable bundle strap",(x,y,z+1.4),(2.55,10.6,.75),"slate",collection,.22)
        for dy in (-4.7,4.7):
            cylinder("Cleat fixing",(x,y+dy,z+1.95),.58,.72,"zinc",collection,sides=8)


def smd(path, objects, *, collision=False):
    text = ["version 1","nodes",'0 "root" -1',"end","skeleton","time 0","0 0 0 0 0 0 0","end"]
    triangles = 0
    if objects:
        text.append("triangles")
        depsgraph=bpy.context.evaluated_depsgraph_get()
        for obj in objects:
            evaluated=obj.evaluated_get(depsgraph)
            mesh=evaluated.to_mesh()
            mesh.calc_loop_triangles()
            basis=obj.matrix_world.to_3x3().inverted().transposed()
            uv=mesh.uv_layers.active
            for triangle in mesh.loop_triangles:
                mat=mesh.materials[triangle.material_index]
                sign=bool(mat.get("placard"))
                tile=mat.get("tile",0)
                text.append("atgis_sign" if sign else "atgis_finish")
                triangles+=1
                for index in triangle.loops:
                    loop=mesh.loops[index]
                    pos=obj.matrix_world@mesh.vertices[loop.vertex_index].co
                    normal=(basis@mesh.corner_normals[index].vector).normalized()
                    u,v=uv.data[index].uv if uv else (.5,.5)
                    if not sign:
                        u=(tile%4+.04+.92*min(1,max(0,u)))*.25
                        v=1-(tile//4+.04+.92*(1-min(1,max(0,v))))*.25
                    # StudioMDL rotates SMD coordinates by +90 degrees about Z.
                    values=(pos.y,-pos.x,pos.z,normal.y,-normal.x,normal.z,u,v)
                    text.append("0 "+" ".join(f"{n:.5f}" for n in values)+" 1 0 1")
            evaluated.to_mesh_clear()
        text.append("end")
    path.write_text("\n".join(text)+"\n",encoding="ascii")
    return triangles


def collection(name):
    coll=bpy.data.collections.new(name)
    bpy.context.scene.collection.children.link(coll)
    return coll


def export(destination):
    destination.mkdir(parents=True,exist_ok=True)
    smd(destination/"idle.smd",[])
    output, stats = {}, {}
    for name in MODELS:
        coll=collection(name)
        if name.endswith("cabinet"):
            dimensions=cabinet(coll,switch=name.startswith("switch"))
        else:
            {"splice":splice,"insulator":insulator,"cable_set":cable_set}[name](coll)
        output[name]=coll
        bpy.context.view_layer.update()
        stats[name]={"triangles":smd(destination/f"{name}.smd",coll.objects)}
        qc=[f'$modelname "atgis/{name}.mdl"',
            f'$body "equipment" "{name}.smd"','$staticprop','$surfaceprop "metal"',
            '$cdmaterials "models/atgis/"','$sequence "idle" "idle.smd" fps 1']
        if name.endswith("cabinet"):
            lod=collection(name+" LOD")
            cabinet(lod,switch=name.startswith("switch"),simplified=True)
            bpy.context.view_layer.update()
            stats[name]["lod_triangles"]=smd(destination/f"{name}_lod.smd",lod.objects)
            qc.extend(('$lod 120 {',f'    replacemodel "{name}.smd" "{name}_lod.smd"','}'))
            for obj in list(lod.objects): bpy.data.objects.remove(obj,do_unlink=True)
            bpy.data.collections.remove(lod)
            hull=collection(name+" Collision")
            depth,width,height=dimensions
            shape=box("Convex cabinet hull",(-1.4,0,height/2),
                      (depth+10.6,width+4.4,height),"shell",hull)
            bpy.context.view_layer.update()
            smd(destination/f"{name}_collision.smd",hull.objects)
            qc.extend((f'$collisionmodel "{name}_collision.smd" {{','    $mass 64','}'))
            shape.display_type="WIRE"
            shape.hide_render=True
            shape.hide_set(True)
        (destination/f"{name}.qc").write_text("\n".join(qc)+"\n",encoding="ascii")
    return output,stats


def point_at(obj,target):
    obj.rotation_euler=(Vector(target)-obj.location).to_track_quat("-Z","Y").to_euler()


def light(collection,name,pos,target,power,size,color):
    data=bpy.data.lights.new(name,"AREA")
    data.energy,data.shape,data.size,data.color=power,"DISK",size,color
    object_=bpy.data.objects.new(name,data)
    collection.objects.link(object_)
    object_.location=pos
    point_at(object_,target)


def number_plate(collection, model_shift, *, switch=False):
    # Editor-only default lettering, matching the live cabinet DataTables.
    depth=28 if switch else 23
    y=12.5 if switch else -1.5
    z=35 if switch else 23
    font_path=Path("C:/Windows/Fonts/arialbd.ttf")
    font=bpy.data.fonts.load(str(font_path),check_existing=True)
    for text, dz, scale in (("КШ-002" if switch else "КШ-001",1.4,1.95),("825 В ⎓",-1.3,1.62)):
        curve=bpy.data.curves.new(text,"FONT")
        curve.body=text
        curve.font=font
        curve.size=scale
        curve.align_x,curve.align_y="CENTER","CENTER"
        obj=bpy.data.objects.new(text,curve)
        collection.objects.link(obj)
        obj.location=Vector((depth/2+2.5,y,z+dz))+model_shift
        from mathutils import Matrix
        obj.rotation_euler=Matrix(((0,0,1),(1,0,0),(0,1,0))).to_euler()
        curve.materials.append(M["painted_mark"])
        bpy.context.view_layer.update()
        mesh=bpy.data.meshes.new_from_object(obj.evaluated_get(bpy.context.evaluated_depsgraph_get()))
        letters=bpy.data.objects.new(text,mesh)
        collection.objects.link(letters)
        letters.matrix_world=obj.matrix_world.copy()
        bpy.data.objects.remove(obj,do_unlink=True)
        bpy.data.curves.remove(curve)
    if font.users == 0:
        bpy.data.fonts.remove(font)


def preview(models, output):
    shifts = {
        "feed_cabinet":Vector((0,-38,0)),"switch_cabinet":Vector((-3,11,0)),
        "splice":Vector((18,51,3)),"insulator":Vector((9,62,0)),"cable_set":Vector((8,65,0))
    }
    scene=bpy.context.scene
    studio=collection("Studio · preview only")
    for name, coll in models.items():
        for obj in coll.objects:
            obj.location+=shifts[name]
    number_plate(studio,shifts["feed_cabinet"])
    number_plate(studio,shifts["switch_cabinet"],switch=True)
    box("Studio floor",(0,0,-1.8),(600,600,2.7),"slate",studio)
    light(studio,"Cool key",(98,-78,153),(0,0,30),225000,100,(.88,.94,1))
    light(studio,"Warm edge",(-64,103,102),(0,5,32),200000,95,(1,.86,.66))
    light(studio,"Front fill",(94,74,69),(0,0,42),80000,86,(.72,.86,1))
    world=bpy.data.worlds.new("ATGIS studio")
    scene.world=world
    world.use_nodes=True
    world.node_tree.nodes["Background"].inputs[0].default_value=(.11,.15,.19,1)
    world.node_tree.nodes["Background"].inputs[1].default_value=.44
    data=bpy.data.cameras.new("Lineup")
    data.type="ORTHO"
    data.ortho_scale=190
    camera=bpy.data.objects.new("Lineup",data)
    studio.objects.link(camera)
    camera.location=(220,-164,115)
    point_at(camera,(0,8,38))
    rear=bpy.data.objects.new("Wall mounting view",data.copy())
    studio.objects.link(rear)
    rear.location=(-172,-198,113)
    rear.data.ortho_scale=162
    point_at(rear,(-1,-11,39))
    scene.camera=camera
    scene.render.engine="CYCLES"
    scene.cycles.samples=14
    scene.cycles.use_denoising=True
    scene.render.threads_mode="FIXED"
    scene.render.threads=8
    scene.render.resolution_x=1480
    scene.render.resolution_y=900
    scene.render.resolution_percentage=100
    scene.render.image_settings.file_format="PNG"
    scene.render.filepath=str(output)
    return rear


def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("--assets",type=Path,required=True)
    parser.add_argument("--textures",type=Path,required=True)
    parser.add_argument("--preview",type=Path,required=True)
    parser.add_argument("--rear-preview",type=Path)
    args=parser.parse_args(sys.argv[sys.argv.index("--")+1:])
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.context.preferences.filepaths.save_version = 0
    configure_materials(args.textures)
    models,stats=export(args.assets/"source")
    rear=preview(models,args.preview)
    bpy.ops.wm.save_as_mainfile(filepath=str(args.assets/"ATGIS_equipment.blend"))
    print(json.dumps(stats),flush=True)
    bpy.ops.render.render(write_still=True)
    if args.rear_preview:
        bpy.context.scene.camera=rear
        bpy.context.scene.render.filepath=str(args.rear_preview)
        bpy.ops.render.render(write_still=True)


if __name__=="__main__":
    main()
