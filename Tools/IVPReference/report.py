"""Render the paired IVP traces as a self-contained, offline Japanese report."""
import json
import base64
import argparse
from pathlib import Path
from compare import samples, rotation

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

def render(folder, baseline=None, impacts=None, sounds=None):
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
    payload = json.dumps(sets,ensure_ascii=False,allow_nan=False,separators=(",",":"))
    output = folder/"trajectories.html"
    preview = ""
    if sounds:
        preview = "<details open><summary>破断音を試聴する</summary><p>Playgrounds 用に Swift で合成した効果音です。</p>"
        for label,filename in [("ロープ","constraint_rope_snap.wav"),("金属","constraint_weld_break.wav")]:
            data = base64.b64encode((sounds/filename).read_bytes()).decode("ascii")
            preview += f'<label>{label}<audio controls preload="none" src="data:audio/wav;base64,{data}"></audio></label>'
        preview += "</details>"
    output.write_text(PAGE.replace("__SAMPLES__",payload).replace("__AUDIO__",preview),encoding="utf-8")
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
#old{color:#694293}#overlay{display:block;margin-bottom:10px}#overlay[hidden]{display:none}#compare{width:auto;margin:0 6px 0 0;vertical-align:middle}#native{color:#1152bc}#swift{color:#ac4407}#diff{color:#006458}
main{font-variant-numeric:tabular-nums}canvas{display:block;width:100%;height:265px;touch-action:pan-y}
input{width:100%;margin:7px 0 13px;accent-color:#154ca1}#step{font-weight:650}
footer{margin-top:14px;overflow-wrap:anywhere} @media(max-width:540px){section{padding:12px}.metrics div{flex:1 1 144px;min-width:0}.metrics div:last-child{flex-basis:100%}}
details{margin:18px 0;background:white;border:1px solid #d6e0ee;border-radius:12px;padding:15px}
summary{cursor:pointer;color:#163e76;font-weight:650}details label{display:inline-block;width:min(100%,393px);padding:0 8px 0 0}
audio{display:block;width:100%;margin-top:5px}
</style></head><body><main>
<small>Garry’s PAD　/　Swift IVP</small><h1>物理シミュレーションの比較</h1>
<p id="summary"></p><section>
<div class="controls">
<label>試験区分<select id="group"></select></label>
<label>条件と物体<select id="case"></select></label>
<label>表示する値<select id="metric"></select></label>
</div><div class="metrics"><div>最大位置差（インチ）<strong id="position"></strong></div><div>最大速度差（インチ毎秒）<strong id="velocity"></strong></div><div><span id="event"></span>（C++ / Swift）<strong id="sleep"></strong></div></div>
<label id="overlay" hidden><input type="checkbox" id="compare" checked>修正前の Swift 版を重ねる（紫の点線）</label>
<div class="legend"><b id="native"></b><b id="swift"></b><b id="old" hidden></b><b id="diff"></b></div>
<canvas aria-label="2つの時系列の折れ線グラフ" id="chart"></canvas>
<label for="slider" id="step"></label>
<input type="range" min="1" step="1" id="slider">
<footer id="meta"></footer><footer id="mismatch" hidden></footer></section>
<p>横軸はステップ数です。スライダーを動かすと各時点の値を読めます。青い実線は手元の C++ 版、橙色の破線は Swift 版です。姿勢差は四元数から求めた相対角で、青線は基準の 0 度です。位置差と速度差は 3 軸を合わせた距離です。</p>
__AUDIO__
<footer>Windows 上で同じ初期条件から比較しました。車両の軌跡は試験用の車体を使っています。実モデルの走行試験と iPad 実機の動作確認は別項目です。</footer>
</main><script>
"use strict";
const traces=__SAMPLES__;
const el=id=>document.getElementById(id), g=el("group"), c=el("case"), m=el("metric"), slider=el("slider"), chart=el("chart");
const metrics={pz:"高さ Z（インチ）",px:"位置 X（インチ）",py:"位置 Y（インチ）",vx:"速度 X（in/s）",vy:"速度 Y（in/s）",vz:"速度 Z（in/s）",wx:"角速度 X（度/s）",wy:"角速度 Y（度/s）",wz:"角速度 Z（度/s）",rotation:"姿勢差（度）",sleep:"静止フラグ",contacts:"接触点数",broken:"累計破断数",Fz:"車輪合計荷重（N）",rpm:"回転数（rpm）",gear:"ギア"};
const groups=[...new Set(traces.map(t=>t.group))];
const fmt=x=>Number(x.toPrecision(7)).toString();
const colors=["#1152bc","#cf580f","#694293"];
let series;
function fill(s,items){s.replaceChildren();for(const [k,v] of items)s.add(new Option(v,k))}
function difference(row,field){return Math.hypot(...["x","y","z"].map(k=>row[field+k][1]-row[field+k][0]))}
function refresh(){
 const trace=traces[Number(c.value)];series=trace.rows;
 el("overlay").hidden=series[0].pz.length<3;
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
 el("mismatch").hidden=!changed.length;
 if(changed.length){
  const at=changed[0],counts=series[at-1].contacts;
  el("mismatch").textContent="接触点数が "+changed.length+" ステップで異なります。最初の差はステップ "+at+" で、C++ が "+counts[0]+" 点、Swift が "+counts[1]+" 点です。";
 }
 slider.max=series.length;slider.value=1+pos.indexOf(Math.max(...pos));draw()
}
function category(){
 const list=traces.map((t,i)=>[i,t.name,t.group]).filter(t=>t[2]===g.value);fill(c,list);
 if(g.value==="連成・拘束")c.value=list[2][0];
 refresh();
 m.value=g.value==="同時多点接触" ? "px" : "pz";draw()
}
function draw(){
 const overlay=!el("overlay").hidden && el("compare").checked;
 const idx=Number(slider.value)-1, values=series.map(r=>r[m.value].slice(0,overlay?3:2)), now=values[idx];
 el("old").hidden=!overlay;
 el("old").textContent=overlay?"修正前　"+fmt(now[2]):"";
 const w=chart.clientWidth,h=chart.clientHeight,ratio=window.devicePixelRatio||1;
 chart.width=w*ratio;chart.height=h*ratio;
 const ctx=chart.getContext("2d");ctx.scale(ratio,ratio);
 let min=Math.min(...values.flat()),max=Math.max(...values.flat());
 if(max===min){max+=.5;min-=.5}
 const X=i=>70+i*(w-85)/(series.length-1), Y=v=>h-29-(v-min)*(h-52)/(max-min);
 ctx.font="12px system-ui";ctx.fillStyle="#536781";ctx.lineWidth=1;
 for(let i=0;i<=4;i++){
  const y=min+(max-min)*i/4;
  ctx.strokeStyle="#dbe4ed";ctx.beginPath();ctx.moveTo(X(0),Y(y));ctx.lineTo(w-15,Y(y));ctx.stroke();
  ctx.fillText(Number(y.toPrecision(5)),0,Y(y)+4,65)
 }
 ctx.textAlign="center";
 for(let i=0;i<=4;i++){const at=Math.round((series.length-1)*i/4);ctx.fillText(at+1,X(at),h-6)}
 for(const n of (overlay?[2,0,1]:[0,1])){
  ctx.lineWidth=2.4;ctx.strokeStyle=colors[n];ctx.setLineDash([[],[6,4],[2,4]][n]);ctx.beginPath();
  values.forEach((r,i)=>{if(i&&["sleep","contacts","gear","broken"].includes(m.value))ctx.lineTo(X(i),Y(values[i-1][n]));ctx.lineTo(X(i),Y(r[n]))});ctx.stroke()
 }
 ctx.setLineDash([]);ctx.lineWidth=1;ctx.strokeStyle="#344761";ctx.beginPath();ctx.moveTo(X(idx),14);ctx.lineTo(X(idx),h-26);ctx.stroke();
 now.forEach((v,n)=>{ctx.fillStyle=colors[n];ctx.beginPath();ctx.arc(X(idx),Y(v),n?3:5,0,2*Math.PI);ctx.fill()});
 el("native").textContent="C++　"+fmt(now[0]);el("swift").textContent="Swift　"+fmt(now[1]);
 el("diff").textContent="C++ と Swift の差　"+fmt(Math.abs(now[1]-now[0]));
 el("step").textContent="ステップ "+(idx+1)+" / "+series.length+"　"+((idx+1)*15)+" ms";
}
el("summary").textContent=traces.reduce((n,t)=>n+t.rows.length,0).toLocaleString("ja-JP")+" サンプル　"+traces.length+" 本の軌跡　1 ステップ 15 ms";
fill(g,groups.map(x=>[x,x]));g.onchange=category;c.onchange=refresh;el("compare").onchange=draw;m.onchange=draw;slider.oninput=draw;
chart.onpointerdown=e=>{slider.value=Math.round(1+(series.length-1)*(e.offsetX-70)/(chart.clientWidth-85));draw()};
window.addEventListener("resize",draw);category();
</script></body></html>"""

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder",type=Path)
    parser.add_argument("--baseline-edges",type=Path,help="Earlier Swift CSV for cases 12 through 19")
    parser.add_argument("--baseline-impacts",type=Path,help="Earlier Swift CSV for simultaneous contacts")
    parser.add_argument("--sounds",type=Path,help="Directory written by the IVP_SOUND_DIR sound test")
    args = parser.parse_args()
    render(args.folder,args.baseline_edges,args.baseline_impacts,args.sounds)
