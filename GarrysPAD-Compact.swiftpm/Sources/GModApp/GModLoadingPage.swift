import Foundation

/// A change to native progress must not reload the current map's thumbnail
/// or reset the stock web page's dark-mode, animation, or server panels.
struct GModLoadingPage: Equatable, Sendable {
    let map: String
    let language: String
    let gameMode: String
    let status: String
    let percent: Int
    let nativeProgress: Bool

    static let viewportScript = """
        (function(){
          if(!document.head || document.querySelector('meta[name="viewport"]')) return;
          const view=document.createElement('meta');
          view.name='viewport';
          view.content='width=device-width,initial-scale=1';
          document.head.appendChild(view);
        })();
        """

    func updateScript(after previous: Self?) -> String? {
        guard self != previous else { return nil }
        let detailsChanged = previous?.map != map || previous?.language != language || previous?.gameMode != gameMode
        // JSON values are passed as data. Translations can include quotes,
        // newlines and markup, and must never be parsed as HTML.
        let data: [String: Any] = [
            "map": map, "language": language, "mode": gameMode,
            "status": status, "percent": max(0, min(percent, 100)),
            "details": detailsChanged, "statusChanged": previous?.status != status,
            "native": nativeProgress
        ]
        guard let json = try? JSONSerialization.data(withJSONObject: data, options: [.sortedKeys]) else {
            return nil
        }
        return """
        (function(p){
          if(!document.body) return;
          if(p.details){
            document.documentElement.lang=p.language;
            if(typeof GameDetails==='function'){
              GameDetails("Garry's PAD","",p.map,1,"","sandbox",1,p.language,p.mode);
            } else {
              const name=document.getElementById('serverMap'), mode=document.getElementById('serverGamemode');
              if(name) name.textContent=p.map;
              if(mode) mode.textContent=p.mode;
              document.body.style.backgroundImage='url("asset://mapimage/'+encodeURIComponent(p.map)+'")';
            }
          }
          if(p.statusChanged && typeof SetStatusChanged==='function') SetStatusChanged(p.status);
          // Leave the authored #spambox and its rules untouched. The
          // mounted .res owns progress as soon as its Metal scene exists.
          let box=document.getElementById('garryspad-loading-fallback');
          if(p.native){ if(box) box.remove(); return; }
          if(!box){
            box=document.createElement('div');
            box.id='garryspad-loading-fallback';
            box.setAttribute('role','status');
            box.style.cssText='position:fixed;right:10px;bottom:10px;padding:10px;'+
              'box-sizing:border-box;width:min(400px,calc(100vw - 20px));'+
              'background:rgba(0,0,0,.68);color:white;font:14px Helvetica,Arial,sans-serif';
            const text=document.createElement('div'), bar=document.createElement('progress');
            bar.max=100;
            bar.style.cssText='display:block;width:100%;margin-top:5px';
            box.appendChild(text);
            box.appendChild(bar);
            document.body.appendChild(box);
          }
          box.firstElementChild.textContent=p.status+'  '+p.percent+'%';
          box.lastElementChild.value=p.percent;
        })(\(String(decoding: json, as: UTF8.self)));
        """
    }
}
