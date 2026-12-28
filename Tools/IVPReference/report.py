"""Render the paired IVP traces as a self-contained, offline Japanese report."""
import csv
import math
import json
import base64
import argparse
from pathlib import Path
from compare import samples, rotation

MECHANISMS = ["剛性ロープ", "張りが緩むとき", "たるみ 6 インチ", "滑車比 2", "偏心した支点", "質量差と重力",
              "直線運動", "移動範囲 −3 ～ +5", "摩擦 50", "モーター駆動", "斜めの軸", "終端とモーター",
              "広い可動域", "各軸の角度制限", "回転のみ", "中心角のずれ", "X 軸を固定", "3 軸の摩擦",
              "1 軸ヒンジへの変換", "滑車とスライダー", "球関節と滑車", "3 種類を逆順に接続"]
COUPLED = ["両側から同時に衝突", "左右を入れ替え", "右が 0.001 インチ遠い", "右が 0.001 インチ近い",
           "四方向からの衝突", "横から板に衝突", "上から板に衝突", "球関節", "ヒンジ", "固定支点からの振り子",
           "球関節とヒンジ", "斜めの軸", "ヒンジ・ロープ・球関節", "ヒンジの摩擦 0.02", "ヒンジの摩擦 1.5",
           "ヒンジの角度制限", "モーター駆動", "角度制限とモーター"]
COUNTS = [3,3,3,3,5,3,3,2,2,2,3,2,4,2,2,2,2,2]
LIMITS = ["ロープ 51.9", "ロープ 52.1", "たるみのあるロープ", "重力で振れるロープ", "質量差と偏心ロープ",
          "ロープへの衝撃", "傾けた棒の交差", "回転だけで接触", "回転する棒の端", "回転しながら交差",
          "固定拘束の荷重 103", "固定拘束の荷重 105", "ねじり 29.6", "ねじり 29.8",
          "ロープ破断後の固定拘束", "固定拘束破断後のロープ"]
SYSTEMS = ["固定拘束", "偏心ロープ", "たるみのあるロープ", "固定拘束とロープ",
           "独立した静止物体", "高速の連鎖衝突", "3段積み", "2本の固定拘束", "二重振り子",
           "ロープと固定拘束", "異なる質量と偏心ロープ", "4物体の混合拘束", "分岐したロープ", "1ステップ内の4物体衝突"]
VEHICLE = ["標準", "追加重力", "操舵", "後退", "低摩擦路", "落下"]
WORLD = {2:"箱の落下", 3:"水中・浮力あり", 4:"水中・浮力なし", 12:"摩擦なし",
         13:"高摩擦", 14:"回転落下", 15:"滑走"}
FREE = {0:"並進と回転", 1:"空気抵抗", 5:"減衰", 6:"強い減衰", 7:"偏心と慣性",
        8:"速度上限", 9:"斜めの移動", 10:"異方性のある形状", 11:"静止判定"}

def group(folder, native, swift, title, labels, steps, subset=False):
    a = samples(folder / (native+".csv"))
    b = samples(folder / (swift+".csv"))
    expected = {(i,j) for i in labels for j in range(1,steps+1)}
    if not expected.issubset(b) or (not subset and set(b) != expected):
        raise ValueError("Incomplete coverage in "+swift)
    result = []
    for i, label in labels.items():
        rows = []
        for j in range(1, steps+1):
            x, y = a[i,j], b[i,j]
            row = {}
            for key in ("px","py","pz","vx","vy","vz","wx","wy","wz","sleep","contacts","broken","Fz","rpm","gear"):
                if key in x:
                    row[key] = [x[key], y[key]]
            if "qw" in x:
                row["rotation"] = [0,rotation(x,y)]
            rows.append(row)
        result.append({"name":label, "id":i, "group":title, "file":swift+".csv", "rows":rows})
    return result

def add_baseline(entry, previous, native):
    i = entry["id"]
    for j,row in enumerate(entry["rows"],1):
        old = previous[i,j]
        for key,values in row.items():
            values.append(rotation(native[i,j],old) if key=="rotation" else old[key])

def condition_summary(folder, entries):
    """Report per-scene maxima, counting a contact discrepancy once per step."""
    conditions = {}
    for entry in entries:
        if entry["file"] in ("mechanisms-swift.csv", "coupled-swift.csv", "systems-swift.csv"):
            scene = entry["id"] // 10
        elif entry["file"] == "world-swift.csv":
            scene = entry["id"]
        else:
            continue
        conditions.setdefault((entry["file"],scene), []).append(entry)
    with (folder / "conditions.csv").open("w", newline="", encoding="utf-8-sig") as out:
        writer = csv.writer(out)
        writer.writerow(["file", "scene", "group", "name", "bodies", "steps", "samples",
                         "max_position_in", "max_velocity_in_s", "max_spin_deg_s", "max_angle_deg",
                         "contact_mismatch_steps", "sleep_mismatch_samples"])
        for (name, scene), bodies in conditions.items():
            first = bodies[0]
            rows = [r for item in bodies for r in item["rows"]]
            def maximum(prefix):
                return max(math.dist([r[prefix+k][0] for k in "xyz"],
                                     [r[prefix+k][1] for k in "xyz"]) for r in rows)
            contacts = sum(any(r["contacts"][0] != r["contacts"][1] for r in step)
                           for step in zip(*(item["rows"] for item in bodies)))
            sleeps = sum(r["sleep"][0] != r["sleep"][1] for r in rows)
            writer.writerow([name, scene, first["group"], first["name"].split(" ・ ")[0],
                             len(bodies), len(first["rows"]), len(rows),
                             *[f"{maximum(k):.9g}" for k in "pvw"],
                             f"{max(r['rotation'][1] for r in rows):.9g}", contacts, sleeps])

def render(folder, baseline=None, impacts=None, sounds=None, sliding=None, focus_stack=False, focus_vehicle=False, focus_four_way=False, focus_chain=False, focus_fast=False, focus_swapped=False):
    sets = []
    for label,groupIDs in [("同時多点接触",range(7)),("球関節とヒンジ",range(7,18))]:
        sets += group(folder,"coupled","coupled-swift",label,
                      {10*i+k:f"{COUPLED[i]} ・ 物体 {k+1}" for i in groupIDs for k in range(COUNTS[i])},60,subset=True)
    if impacts:
        previous = samples(impacts)
        native = samples(folder/"coupled.csv")
        for entry in sets:
            i = entry["id"]
            if i < 70:
                add_baseline(entry,previous,native)
    for label, indices in [("滑車",range(6)), ("スライダー",range(6,12)),
                           ("AdvBallsocket",range(12,19)), ("複合拘束",range(19,22))]:
        sets += group(folder,"mechanisms","mechanisms-swift",label,
                      {10*i+k:f"{MECHANISMS[i]} ・ 物体 {k+1}" for i in indices
                       for k in range(2 if i<19 else (4 if i==21 else 3))},60,subset=True)
    order = [8,7,9,6,0,1,2,3,4,5,10,11,12,13,14,15]
    edges = group(folder,"limits","limits-swift","破断と回転接触",
                 {2*i+k+(i==15):f"{LIMITS[i]} ・ 物体 {k+1}" for i in order for k in range(3 if i>=14 else 2)},60)
    sets += edges
    if baseline:
        previous = samples(baseline)
        expected = {(i,j) for i in range(12,20) for j in range(1,61)}
        if not expected.issubset(previous):
            raise ValueError("Incomplete rotating edge baseline")
        native = samples(folder/"limits.csv")
        for entry in edges:
            i = entry["id"]
            if 12 <= i < 20:
                add_baseline(entry,previous,native)
    sets += group(folder,"systems","systems-swift","連成・拘束",
                 {10*i+k:f"{SYSTEMS[i]} ・ 物体 {k+1}" for i in [6,5,13,9,10,11,12,7,8,3,0,1,2,4]
                  for k in range(2 if i<3 else (4 if i in (11,13) else 3))},120)
    sets += group(folder,"reference","world-swift","床・水中",WORLD,160)
    sets += group(folder,"vehicle","car-swift","車両",dict(enumerate(VEHICLE)),290)
    sets += group(folder,"pairs","contact-swift","2物体の衝突",
                  {i:["高速","低速","回転"][i//2]+" ・ 物体 "+str(1+i%2) for i in range(6)},24)
    sets += group(folder,"joint","joint-swift","関節",{i:f"条件 {i}" for i in range(3)},40)
    sets += group(folder,"reference","swift","単体",FREE,160)
    if sliding:
        sources = [("world-swift.csv","reference.csv"), ("systems-swift.csv","systems.csv")]
        if (sliding/"contact-swift.csv").exists():
            sources.append(("contact-swift.csv","pairs.csv"))
        if (sliding/"car-swift.csv").exists():
            sources.append(("car-swift.csv","vehicle.csv"))
        for current, reference in sources:
            previous = samples(sliding/current)
            native = samples(folder/reference)
            for entry in sets:
                if entry["file"] == current:
                    add_baseline(entry,previous,native)
    condition_summary(folder,sets)
    payload = json.dumps(sets,ensure_ascii=False,allow_nan=False,separators=(",",":"))
    output = folder/"trajectories.html"
    preview = ""
    if sounds:
        preview = "<details open><summary>破断音を試聴する</summary><p>Playgrounds 用に Swift で合成した効果音です。</p>"
        for label,filename in [("ロープ","constraint_rope_snap.wav"),("金属","constraint_weld_break.wav")]:
            data = base64.b64encode((sounds/filename).read_bytes()).decode("ascii")
            preview += f'<label>{label}<audio controls preload="none" src="data:audio/wav;base64,{data}"></audio></label>'
        preview += "</details>"
    page = PAGE.replace("__SAMPLES__",payload).replace("__AUDIO__",preview)
    page = page.replace("__FOCUS_SWAPPED__",json.dumps(focus_swapped))
    page = page.replace("__FOCUS_FAST__",json.dumps(focus_fast))
    page = page.replace("__FOCUS_CHAIN__",json.dumps(focus_chain))
    page = page.replace("__FOCUS_FOUR_WAY__",json.dumps(focus_four_way))
    page = page.replace("__FOCUS_VEHICLE__",json.dumps(focus_vehicle))
    output.write_text(page.replace("__FOCUS_STACK__",json.dumps(focus_stack)),encoding="utf-8")
    print(output, len(sets), "traces,", sum(len(s["rows"]) for s in sets), "samples")

PAGE = r"""<!doctype html>
<html lang="ja"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>IVP 物理比較</title>
<style>
*{box-sizing:border-box}body{margin:0;background:#f6f7fa;color:#142941;font-family:system-ui,sans-serif}
main{max-width:1040px;margin:auto;padding:clamp(14px,4vw,42px)}h1{font-size:clamp(23px,4vw,35px);margin:.3em 0}
small,p,footer{color:#4f627a;line-height:1.65}small{font-weight:650;letter-spacing:.05em}
p{font-size:14px;margin:6px 0 18px}section{padding:20px;background:white;border:1px solid #d6e0ee;border-radius:14px}
.controls,.metrics,.legend{display:flex;gap:14px;flex-wrap:wrap}.controls label{flex:1 1 170px;min-width:0}
label,footer{font-size:13px}select{display:block;font:inherit;font-size:16px;border:1px solid #adc0d4;border-radius:7px;padding:10px;width:100%;margin-top:5px;color:#142941;background:white}
.metrics{margin:20px 0;gap:8px}.metrics div{background:#eff4fa;border-radius:9px;flex:1 1 175px;padding:12px;color:#354e69;font-size:13px}
strong{display:block;font-size:clamp(18px,3vw,24px);letter-spacing:-.03em;color:#0f233d;margin-top:3px}
.legend{font-size:14px;justify-content:space-between;margin-top:10px;align-items:center}
#old{color:#694293}#overlay,#range{display:block;margin-bottom:10px}#overlay[hidden],#range[hidden]{display:none}#compare,#early{width:auto;margin:0 6px 0 0;vertical-align:middle}#native{color:#1152bc}#swift{color:#ac4407}#diff{color:#006458}
main{font-variant-numeric:tabular-nums}canvas{display:block;width:100%;height:265px;touch-action:pan-y}
input{width:100%;margin:7px 0 13px;accent-color:#154ca1}#step{font-weight:650}
footer{margin-top:14px;overflow-wrap:anywhere} @media(max-width:540px){section{padding:12px}.metrics div{flex:1 1 144px;min-width:0}.metrics div:last-child{flex-basis:100%}}
details{margin:18px 0;background:white;border:1px solid #d6e0ee;border-radius:12px;padding:15px}
summary{cursor:pointer;color:#163e76;font-weight:650}details label{display:inline-block;width:min(100%,393px);padding:0 8px 0 0}
audio{display:block;width:100%;margin-top:5px}
#peaks{margin:0 0 16px}#peaks span{display:block;font-size:13px;color:#354e69}
#peaks div{display:grid;grid-template-columns:repeat(auto-fit,minmax(174px,1fr));gap:7px;margin-top:7px}
#peaks button{font:inherit;font-size:13px;line-height:1.55;text-align:left;padding:8px 10px;border:1px solid #cedcec;border-radius:8px;background:white;color:#203f64;cursor:pointer}
#peaks button:hover,#peaks button:focus-visible{background:#e5f2ff;border-color:#174b88}
#peaks b{display:block;font-size:14px;color:#006458}
#peaks .worse b{color:#a94012}#peaks .same b{color:#4b607b}
#impacts{display:flex;flex-wrap:wrap;gap:6px;margin:0 0 18px}
#impacts a{font-size:13px;border:1px solid #ccdaec;color:#1c4c84;text-decoration:none;border-radius:7px;padding:7px 10px}
#impacts a[aria-current],#impacts a:hover{color:white;background:#174b88;border-color:#174b88}
</style></head><body><main>
<small>Garry’s PAD　/　Swift IVP</small><h1>物理シミュレーションの比較</h1>
<p id="summary"></p><section>
<nav aria-label="衝突の比較" id="impacts"></nav>
<aside id="peaks" hidden><span>この条件の最大誤差（全物体・全ステップ）　前回 → 今回　選ぶと今回の最大差の時点を表示</span><div id="peakButtons"></div></aside>
<div class="controls">
<label>試験区分<select id="group"></select></label>
<label>条件と物体<select id="case"></select></label>
<label>表示する値<select id="metric"></select></label>
</div><div class="metrics"><div>選択物体の最大位置差（in）<strong id="position"></strong></div><div>選択物体の最大速度差（in/s）<strong id="velocity"></strong></div><div><span id="event"></span>（C++ / Swift）<strong id="sleep"></strong></div></div>
<label id="range" hidden><input type="checkbox" id="early" checked>衝突直後の 6 ステップを拡大</label>
<label id="overlay" hidden><input type="checkbox" id="compare" checked>修正前の Swift 版を重ねる（紫の点線）</label>
<div class="legend"><b id="native"></b><b id="swift"></b><b id="old" hidden></b><b id="diff"></b></div>
<canvas aria-label="2つの時系列の折れ線グラフ" id="chart"></canvas>
<label for="slider" id="step"></label>
<input type="range" min="1" step="1" id="slider">
<footer id="meta"></footer><footer id="mismatch" hidden></footer>
<details id="paths" hidden><summary>同じ場面の全物体の軌跡を表示</summary>
<canvas aria-label="剛体の中心座標を平面に投影した軌跡" id="map"></canvas>
<small id="projection"></small></details></section>
<p>横軸はステップ数です。最大差は選択した物体の全ステップで集計しています。スライダーを動かすと各時点の値を読めます。青い実線は手元の C++ 版、橙色の破線は Swift 版です。差のグラフは C++ を基準の 0 として表示します。姿勢差は四元数から求めた相対角です。位置差と速度差は 3 軸を合わせた距離です。</p>
__AUDIO__
<footer>Windows 上で同じ初期条件から比較しました。車両の軌跡は試験用の車体を使っています。実モデルの走行試験と iPad 実機の動作確認は別項目です。</footer>
</main><script>
"use strict";
const traces=__SAMPLES__;
const el=id=>document.getElementById(id), g=el("group"), c=el("case"), m=el("metric"), slider=el("slider"), chart=el("chart");
const metrics={positionError:"位置差の大きさ（インチ）",velocityError:"速度差の大きさ（in/s）",spinError:"角速度差の大きさ（度/s）",pz:"高さ Z（インチ）",px:"位置 X（インチ）",py:"位置 Y（インチ）",vx:"速度 X（in/s）",vy:"速度 Y（in/s）",vz:"速度 Z（in/s）",wx:"角速度 X（度/s）",wy:"角速度 Y（度/s）",wz:"角速度 Z（度/s）",rotation:"姿勢差（度）",sleep:"静止フラグ",contacts:"接触点数",broken:"累計破断数",Fz:"車輪合計荷重（N）",rpm:"回転数（rpm）",gear:"ギア"};
const groups=[...new Set(traces.map(t=>t.group))];
const fmt=x=>Number(x.toPrecision(7)).toString();
const colors=["#1152bc","#cf580f","#694293"];
let series;
function fill(s,items){s.replaceChildren();for(const [k,v] of items)s.add(new Option(v,k))}
function difference(row,field,idx=1){return Math.hypot(...["x","y","z"].map(k=>row[field+k][idx]-row[field+k][0]))}
function peaks(trace){
 const enabled=["coupled-swift.csv","systems-swift.csv"].includes(trace.file) &&
    trace.rows[0].px.length===3 && trace.rows[0].rotation;
 el("peaks").hidden=!enabled;
 if(!enabled)return;
 const zone=el("peakButtons");zone.replaceChildren();
 for(const [axis,title,metric] of [["p","位置（in）","positionError"],["v","速度（in/s）","velocityError"],["w","角速度（°/s）","spinError"],["q","姿勢角（°）","rotation"]]){
   let before=0,after=-1,at=0,body=0;
   traces.forEach((s,i)=>{
     if(s.file!==trace.file || Math.floor(s.id/10)!==Math.floor(trace.id/10))return;
     s.rows.forEach((row,n)=>{
       const error=j=>axis==="q"?row.rotation[j]:difference(row,axis,j);
       before=Math.max(before,error(2));
       const value=error(1);
       if(value>after){after=value;at=n;body=i}
     });
   });
   const button=document.createElement("button"),value=document.createElement("b");
   const rank=zone.children.length;button.type="button";button.textContent=title;
   const compact=x=>Number(x.toPrecision(5)).toString();
   value.textContent=compact(before)+" → "+compact(after);
   if(after>before)button.className="worse";
   if(after===before)button.className="same";
   button.append(value);
   button.onclick=()=>{
     el("early").checked=false;c.value=String(body);refresh();m.value=metric;
     slider.value=at+1;draw();zone.children[rank]?.focus({preventScroll:true});
   };
   zone.append(button);
 }
}
function refresh(){
 const trace=traces[Number(c.value)];series=trace.rows;peaks(trace);
 for(const row of series){
  if(row.px && row.py && row.pz)row.positionError=row.px.map((_,i)=>difference(row,"p",i));
  if(row.vx && row.vy && row.vz)row.velocityError=row.vx.map((_,i)=>difference(row,"v",i));
  if(row.wx && row.wy && row.wz)row.spinError=row.wx.map((_,i)=>difference(row,"w",i));
 }
 el("overlay").hidden=series[0].pz.length<3;
 el("range").hidden=trace.group!=="同時多点接触";
 el("paths").hidden=!(trace.file==="coupled-swift.csv" || trace.file==="mechanisms-swift.csv" || trace.file==="systems-swift.csv");
 const options=Object.entries(metrics).filter(([k])=>k in series[0]);
 const prior=m.value;fill(m,options);if(prior in series[0])m.value=prior;
 const pos=series.map(r=>difference(r,"p")), speed=series.map(r=>difference(r,"v"));
 el("position").textContent=fmt(Math.max(...pos));el("velocity").textContent=fmt(Math.max(...speed));
 const isLimit="broken" in series[0] && (trace.id<12 || trace.id>=20);
 const field=isLimit?"broken":"sleep";
 el("event").textContent=isLimit?"破断ステップ":"最初の静止ステップ";
 el("sleep").textContent=field in series[0]?[0,1].map(i=>series.findIndex(r=>r[field][i]===1)+1||"なし").join(" / "):"記録対象外";
 if(isLimit && prior==="pz")m.value=trace.id>=24&&trace.id<=27?"wx":"vx";
 el("meta").textContent=trace.file+"　条件 "+trace.id+"　"+series.length+" ステップ";
 const changed=series.flatMap((r,i)=>r.contacts && r.contacts[0]!==r.contacts[1]?[i+1]:[]);
 el("mismatch").hidden=!series[0].contacts;
 if(!changed.length && series[0].contacts)
  el("mismatch").textContent=series.length+" ステップすべてで接触点数が一致しました。位置差と姿勢差は個別に確認できます。";
 if(changed.length){
  const at=changed[0],counts=series[at-1].contacts;
  el("mismatch").textContent="接触点数が "+changed.length+" ステップで異なります。最初の差はステップ "+at+" で、C++ が "+counts[0]+" 点、Swift が "+counts[1]+" 点です。";
 }
 const previous=series.flatMap((r,i)=>r.contacts?.length===3 && r.contacts[0]!==r.contacts[2]?[i+1]:[]);
 if(previous.length)
   el("mismatch").textContent+=" 修正前は "+previous.length+" ステップで異なり、最初の差はステップ "+previous[0]+" でした。";
 slider.max=series.length;slider.value=changed[0]||previous[0]||(1+pos.indexOf(Math.max(...pos)));
 if((focusVehicle && (trace.group==="車両" || trace.group==="床・水中")) || (focusFour && trace.group==="同時多点接触") || (focusChain && trace.group==="連成・拘束")){
  const index=series[0].px.length===3 && el("compare").checked?2:1;
  const distances=series.map(r=>r.positionError[index]);
  slider.value=distances.indexOf(Math.max(...distances))+1;
 }
 if(!el("range").hidden && el("early").checked)slider.value=changed[0]||1;
 draw()
}
function category(){
 const list=traces.map((t,i)=>[i,t.name,t.group]).filter(t=>t[2]===g.value);fill(c,list);
 if(g.value==="連成・拘束")c.value=list.find(([i])=>traces[i].id===(focusChain?132:62))[0];
 if(g.value==="車両" && focusVehicle)c.value=list.find(([i])=>traces[i].id===2)[0];
 if(g.value==="床・水中" && (sliding || focusVehicle))c.value=list.find(([i])=>traces[i].id===(focusVehicle?13:15))[0];
 if(g.value==="同時多点接触")c.value=list.find(([i])=>traces[i].id===(focusFour?42:43))[0];
 refresh();
 m.value=({"連成・拘束":focusChain?"positionError":focusStack?"contacts":"pz","同時多点接触":focusFour?"positionError":"contacts","車両":focusVehicle?"positionError":"pz","床・水中":focusVehicle?"positionError":sliding?"contacts":"pz","スライダー":"px","AdvBallsocket":"wz"})[g.value] || "pz";
 draw()
}
function plotCenters(idx,limit,overlay){
 const area=el("paths");
 if(area.hidden || !area.open)return;
 const trace=traces[Number(c.value)],scene=Math.floor(trace.id/10);
 const bodies=traces.filter(t=>t.file===trace.file && Math.floor(t.id/10)===scene);
 const xy=trace.file==="coupled-swift.csv"?scene!==6:trace.file==="mechanisms-swift.csv"&&scene>=6&&scene<19;
 const yKey=xy?"py":"pz", canvas=el("map"),ctx=canvas.getContext("2d");
 const w=canvas.clientWidth,h=canvas.clientHeight,r=window.devicePixelRatio||1;
 canvas.width=w*r;canvas.height=h*r;ctx.scale(r,r);
 const order=overlay?[2,0,1]:[0,1];
 const points=bodies.flatMap(t=>t.rows.slice(0,limit));
 const bounds=k=>{
  const values=points.flatMap(row=>order.map(n=>row[k][n]));
  return [Math.min(...values),Math.max(...values)]
 };
 const [x0,x1]=bounds("px"),[y0,y1]=bounds(yKey);
 const scale=Math.min((w-56)/Math.max(1,x1-x0),(h-56)/Math.max(1,y1-y0));
 const X=x=>w/2+(x-(x0+x1)/2)*scale,Y=y=>h/2-(y-(y0+y1)/2)*scale;
 const unit=Math.pow(2,Math.floor(Math.log2(60/scale)));
 ctx.font="12px system-ui";ctx.fillStyle="#536781";
 ctx.fillRect(3,h-18,unit*scale,1.5);ctx.fillText(unit+" in",3,h-24);
 for(const n of order)for(const t of bodies){
  const selected=t===trace, row=t.rows[idx], x=X(row.px[n]),y=Y(row[yKey][n]);
  ctx.strokeStyle=ctx.fillStyle=colors[n];ctx.lineWidth=selected?2.5:1.5;
  ctx.globalAlpha=selected?1:0.7;ctx.setLineDash([[],[5,3],[2,4]][n]);
  ctx.beginPath();for(const v of t.rows.slice(0,limit))ctx.lineTo(X(v.px[n]),Y(v[yKey][n]));ctx.stroke();
  ctx.setLineDash([]);ctx.beginPath();ctx.arc(x,y,(n===0?5:n===1?3:4)+(selected?2:0),0,Math.PI*2);ctx.fill()
 }
 ctx.globalAlpha=1;
 for(const t of bodies){
  const row=t.rows[idx],x=X(row.px[1]),y=Y(row[yKey][1]);
  ctx.fillStyle="#142941";ctx.font=(t===trace?"bold ":"")+"13px system-ui";
  ctx.fillText(t.id%10+1,x+9,y-6)
 }
 el("projection").textContent=(xy?"上面 X–Y":"側面 X–Z")+"　点はステップ "+(idx+1)+" の中心位置、数字は物体番号。太線が選択中の物体です。"
}
el("paths").ontoggle=draw;
function draw(){
 const overlay=!el("overlay").hidden && el("compare").checked;
 const limit=!el("range").hidden && el("early").checked?6:series.length;
 slider.max=limit;
 const idx=Number(slider.value)-1, values=series.slice(0,limit).map(r=>r[m.value].slice(0,overlay?3:2)), now=values[idx];
 el("old").hidden=!overlay;
 el("old").textContent=overlay?"修正前　"+fmt(now[2]):"";
 const w=chart.clientWidth,h=chart.clientHeight,ratio=window.devicePixelRatio||1;
 chart.width=w*ratio;chart.height=h*ratio;
 const ctx=chart.getContext("2d");ctx.scale(ratio,ratio);
 let min=Math.min(...values.flat()),max=Math.max(...values.flat());
 if(max===min){max+=.5;min-=.5}
 const X=i=>70+i*(w-85)/(limit-1), Y=v=>h-29-(v-min)*(h-52)/(max-min);
 ctx.font="12px system-ui";ctx.fillStyle="#536781";ctx.lineWidth=1;
 for(let i=0;i<=4;i++){
  const y=min+(max-min)*i/4;
  ctx.strokeStyle="#dbe4ed";ctx.beginPath();ctx.moveTo(X(0),Y(y));ctx.lineTo(w-15,Y(y));ctx.stroke();
  ctx.fillText(Number(y.toPrecision(5)),0,Y(y)+4,65)
 }
 ctx.textAlign="center";
 const ticks=limit===6?5:4;for(let i=0;i<=ticks;i++){const at=Math.round((limit-1)*i/ticks);ctx.fillText(at+1,X(at),h-6)}
 for(const n of (overlay?[2,0,1]:[0,1])){
  ctx.lineWidth=2.4;ctx.strokeStyle=colors[n];ctx.setLineDash([[],[6,4],[2,4]][n]);ctx.beginPath();
  values.forEach((r,i)=>{if(i&&["sleep","contacts","gear","broken"].includes(m.value))ctx.lineTo(X(i),Y(values[i-1][n]));ctx.lineTo(X(i),Y(r[n]))});ctx.stroke()
 }
 ctx.setLineDash([]);ctx.lineWidth=1;ctx.strokeStyle="#344761";ctx.beginPath();ctx.moveTo(X(idx),14);ctx.lineTo(X(idx),h-26);ctx.stroke();
 now.forEach((v,n)=>{ctx.fillStyle=colors[n];ctx.beginPath();ctx.arc(X(idx),Y(v),n?3:5,0,2*Math.PI);ctx.fill()});
 el("native").textContent="C++　"+fmt(now[0]);el("swift").textContent="Swift　"+fmt(now[1]);
 const isError=m.value.endsWith("Error") || m.value==="rotation";
 el("diff").textContent=overlay && isError && now[2]>0
   ? now[1]===now[2]?"修正前と同じ":("この時点の誤差が "+(Math.abs(1-now[1]/now[2])*100).toFixed(1)+"% "+(now[1]<now[2]?"減少":"増加"))
   : "C++ と Swift の差　"+fmt(Math.abs(now[1]-now[0]));
 for(const link of el("impacts").children) {
   if(traces[link.dataset.index].file===traces[c.value].file && Math.floor(traces[link.dataset.index].id/10)===Math.floor(traces[c.value].id/10))link.setAttribute("aria-current","true");
   else link.removeAttribute("aria-current");
 }
 plotCenters(idx,limit,overlay);
 el("step").textContent="ステップ "+(idx+1)+" / "+series.length+"　"+((idx+1)*15)+" ms";
}
el("summary").textContent=traces.reduce((n,t)=>n+t.rows.length,0).toLocaleString("ja-JP")+" サンプル　"+traces.length+" 本の軌跡　1 ステップ 15 ms";
fill(g,groups.map(x=>[x,x]));g.onchange=category;c.onchange=refresh;el("compare").onchange=draw;m.onchange=draw;slider.oninput=draw;
el("early").onchange=draw;
chart.onpointerdown=e=>{slider.value=Math.round(1+(Number(slider.max)-1)*(e.offsetX-70)/(chart.clientWidth-85));draw()};
const sliding=traces.some(t=>t.file==="world-swift.csv" && t.rows[0].contacts?.length===3);
const focusStack=__FOCUS_STACK__;
const focusVehicle=__FOCUS_VEHICLE__;
const focusFour=__FOCUS_FOUR_WAY__;
const focusChain=__FOCUS_CHAIN__;
if(focusChain){g.value="連成・拘束";el("early").checked=false}
else if(focusFour){g.value="同時多点接触";el("early").checked=false}
else if(focusVehicle)g.value="車両";
else if(focusStack)g.value="連成・拘束";
else if(sliding)g.value="床・水中";
window.addEventListener("resize",draw);category();
if(focusStack){slider.value=21;draw()}
const jumps=new Map();
for(const [key,label,source,id] of [
 ["fast","高速3物体","systems",51],["both","両側同時","coupled",1],
 ["swapped","左右反転","coupled",11],["far","右を0.001インチ遠く","coupled",21],
 ["near","右を0.001インチ近く","coupled",31],["cross","四方向","coupled",40],
 ["chain","4物体連鎖","systems",132]]) {
 const index=traces.findIndex(t=>t.file===source+"-swift.csv" && t.id===id);
 if(index<0)continue;
 const link=document.createElement("a");
 link.textContent=label;link.href="#"+key;link.dataset.index=String(index);
 el("impacts").append(link);
 function show(){
   g.value=traces[index].group;el("early").checked=false;
   category();c.value=String(index);refresh();m.value="positionError";
   const i=series[0].px.length>2 && el("compare").checked?2:1;
   const values=series.map(r=>r.positionError[i]);
   slider.value=values.indexOf(Math.max(...values))+1;draw();
 }
 jumps.set(key,show);
 link.addEventListener("click",()=>{if(location.hash===link.hash)show()});
}
function openImpact(){const show=jumps.get(location.hash.slice(1));if(show)show();else draw()}
window.addEventListener("hashchange",openImpact);
if (!location.hash && __FOCUS_SWAPPED__ && jumps.has("swapped")) jumps.get("swapped")();
else if (!location.hash && __FOCUS_FAST__ && jumps.has("fast")) jumps.get("fast")();else openImpact()
</script></body></html>"""

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder",type=Path)
    parser.add_argument("--baseline-edges",type=Path,help="Earlier Swift CSV for cases 12 through 19")
    parser.add_argument("--baseline-impacts",type=Path,help="Earlier Swift CSV for simultaneous contacts")
    parser.add_argument("--sounds",type=Path,help="Directory written by the IVP_SOUND_DIR sound test")
    parser.add_argument("--baseline-sliding",type=Path,help="Previous world, systems and optional vehicle CSV directory")
    focus = parser.add_mutually_exclusive_group()
    focus.add_argument("--focus-vehicle",action="store_true",help="Open the steering position error plot first")
    focus.add_argument("--focus-swapped", action="store_true", help="Open the swapped simultaneous impact first")
    focus.add_argument("--focus-fast",action="store_true",help="Compare the fast three-body impacts first")
    focus.add_argument("--focus-chain",action="store_true",help="Open the four-body chain position error plot first")
    focus.add_argument("--focus-four-way",action="store_true",help="Open the full four-way position error plot first")
    focus.add_argument("--focus-stack",action="store_true",help="Open the three-body stack contact trace first")
    args = parser.parse_args()
    render(args.folder,args.baseline_edges,args.baseline_impacts,args.sounds,args.baseline_sliding,args.focus_stack,args.focus_vehicle,args.focus_four_way,args.focus_chain,args.focus_fast,args.focus_swapped)
