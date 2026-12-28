import Foundation

/// The windows about cookies that every site opens again and again. You answer once in the app, and this
/// script presses the same answer on every page. It touches nothing but such windows.
enum Consent: String, CaseIterable, Identifiable {
    case needed, all, ask

    var id: String { rawValue }
    var title: String { ["needed": "Только нужные", "all": "Принимать всё", "ask": "Спрашивать"][rawValue]! }

    /// nil: you want to answer every time.
    var script: String? { self == .ask ? nil : Self.source.replacingOccurrences(of: "__ALL__", with: self == .all ? "true" : "false") }

    static let source = """
    (function(all){
      if(window.__consent) return; window.__consent=true;
      var no=/^(reject( all)?|refuse( non[- ]essential cookies)?|decline( all)?|decline optional cookies|only allow essential cookies|(only |use )?(necessary|essential)( cookies)?( only)?|continue without accepting|(alle )?(ablehnen|zur(ü|ue)ckweisen)|alles? ablehnen|optionale cookies ablehnen|nur (notwendige|erforderliche|essenzielle)( cookies)?( erlauben| zulassen| verwenden)?|отклонить( вс(е|ё))?|отклонить необязательные( файлы cookie)?|отказаться|только (необходимые|обязательные|нужные)( файлы)?( cookie)?|разрешить только (необходимые|обязательные).*|відхилити( все| всі)?|лише необхідні.*)$/i;
      var yes=/^(accept( all)?( cookies)?|allow all( cookies)?|allow( all)? cookies|i agree|agree( to all)?|got it|ok|alle(s)? (akzeptieren|annehmen|erlauben|zulassen)|alle cookies (akzeptieren|erlauben|zulassen)|akzeptieren|zustimmen|принять( вс(е|ё))?( файлы cookie)?|разрешить( все)?( файлы)?( cookie)?|согласен|прийняти( все| всі)?|дозволити( всі| усі)?.*)$/i;
      var about=/cookie|куки|consent|einwillig|datenschutz|персональн.{0,20}данн/i;
      function words(n){ return ((n.innerText||n.value||'').trim()||n.getAttribute('aria-label')||'').replace(/\\s+/g,' ').trim(); }
      function shown(n){ var b=n.getBoundingClientRect(); return b.width>20&&b.height>10&&getComputedStyle(n).visibility!=='hidden'; }
      // Buttons, also those in the open shadow of a page's own elements.
      function buttons(root,list){
        root.querySelectorAll('button,[role=button],input[type=submit],a[role=button],a.button').forEach(function(n){ list.push(n); });
        root.querySelectorAll('*').forEach(function(n){ if(n.shadowRoot) buttons(n.shadowRoot,list); });
        return list;
      }
      // Only inside something that speaks about cookies, and that is not the whole page.
      function fits(n){
        if(/(^|\\.)consent\\.(youtube|google)\\./.test(location.hostname)) return true;
        for(var i=0,p=n;i<9&&p;i++){
          p=p.parentElement||(p.getRootNode&&p.getRootNode().host)||null;
          if(!p||p===document.body||p===document.documentElement) return false;
          var t=p.innerText||''; if(!t&&p.shadowRoot) t=p.shadowRoot.textContent||'';
          if(t.length>6000) return false;
          if(about.test(t)) return true;
        }
        return false;
      }
      var known=all?['#onetrust-accept-btn-handler','[data-a-target="consent-banner-accept"]','#CybotCookiebotDialogBodyLevelButtonLevelOptinAllowAll']
                   :['#onetrust-reject-all-handler','#CybotCookiebotDialogBodyButtonDecline'];
      var done=0, from=Date.now();
      function look(){
        if(done>3) return;
        for(var i=0;i<known.length;i++){ var k=document.querySelector(known[i]); if(k&&shown(k)){ done++; k.click(); return; } }
        var list=buttons(document,[]).filter(function(n){ var w=words(n); return w.length>1&&w.length<60&&(all?yes:no).test(w)&&shown(n)&&fits(n); });
        if(list.length){ done++; list[0].click(); }
      }
      var timer=0;
      function soon(){ if(timer||Date.now()-from>90000) return; timer=setTimeout(function(){ timer=0; try{ look(); }catch(e){} },350); }
      new MutationObserver(soon).observe(document.documentElement,{childList:true,subtree:true});
      soon(); setTimeout(soon,1500); setTimeout(soon,4000);
    })(__ALL__)
    """
}
