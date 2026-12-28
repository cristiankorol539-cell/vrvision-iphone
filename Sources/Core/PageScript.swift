/// What a swipe does inside a web page. The page only lets us in through JavaScript.
enum PageScript {
    /// Call it with: x, y (where the finger is), dx, dy (which way to go on: 1, -1 or 0).
    static let swipe = """
    (function(x,y,dx,dy){
      var go=dy||dx, up=!!dy, start=document.elementFromPoint(x,y)||document.body, page=document.scrollingElement;
      function size(n){ return up?n.clientHeight:n.clientWidth; }
      function place(n){ var s=getComputedStyle(n), at=up?n.scrollTop:n.scrollLeft, all=up?n.scrollHeight:n.scrollWidth;
        return /reverse/.test(s.flexDirection)&&at<=0 ? at+all-size(n) : at; }
      function moves(n){
        var s=getComputedStyle(n), all=up?n.scrollHeight:n.scrollWidth, part=size(n), over=up?s.overflowY:s.overflowX;
        if(all-part<8||part<60) return false;
        if(n===page){ var b=getComputedStyle(document.body); if(/hidden|clip/.test(over)||over==='visible'&&/hidden|clip/.test(up?b.overflowY:b.overflowX)) return false; }
        else if(!/auto|scroll|overlay/.test(over)) return false;
        var at=place(n); return go>0 ? at+part<all-3 : at>3;
      }
      // Our own soft movement: the browser's one gets stuck on pages that snap from film to film.
      function glide(n,by){
        if(n.__glide) n.__glide.stop();
        var key=up?'scrollTop':'scrollLeft', from=n[key], snap=n.style.scrollSnapType, soft=n.style.scrollBehavior, t0=performance.now(), next=0, last=0;
        n.style.scrollSnapType='none'; n.style.scrollBehavior='auto';
        function stop(){ cancelAnimationFrame(next); clearTimeout(last); n.style.scrollSnapType=snap; n.style.scrollBehavior=soft; n.__glide=null; }
        function step(){
          var k=Math.min(1,(performance.now()-t0)/340);
          n[key]=from+by*(1-Math.pow(1-k,3));
          if(k<1) next=requestAnimationFrame(step); else stop();
        }
        n.__glide={stop:stop};
        next=requestAnimationFrame(step);
        last=setTimeout(function(){ n[key]=from+by; stop(); },480); // also when the page skips its pictures
      }
      for(var n=start;n;n=n.parentElement||(n.getRootNode&&n.getRootNode().host)||null){
        if(!moves(n)) continue;
        var part=size(n), by=go*part*0.72, s=getComputedStyle(n), snap=s.scrollSnapType;
        if(snap&&snap!=='none'){
          by=go*part;
          // Exactly to the next film.
          var row=n; while(row.children.length===1) row=row.children[0];
          var zero=n===page?0:(up?n.getBoundingClientRect().top:n.getBoundingClientRect().left), best=null;
          for(var i=0;i<row.children.length;i++){
            var b=row.children[i].getBoundingClientRect(), d=(up?b.top:b.left)-zero;
            if((up?b.height:b.width)>part*0.3 && d*go>part*0.2 && (best===null||Math.abs(d)<Math.abs(best))) best=d;
          }
          if(best!==null) by=best;
        }
        glide(n,by); return 'scroll '+n.tagName+'#'+n.id+' '+Math.round(by);
      }
      // Nothing scrolls here: the page moves things itself when it feels a finger, or by the arrow keys.
      var seen=start.getBoundingClientRect(), far=(up?innerHeight:innerWidth)*0.55, heard=false;
      function key(){
        var k=up?(go>0?'ArrowDown':'ArrowUp'):(go>0?'ArrowRight':'ArrowLeft'), c={ArrowLeft:37,ArrowUp:38,ArrowRight:39,ArrowDown:40}[k];
        ['keydown','keyup'].forEach(function(w){ (document.activeElement||document.body).dispatchEvent(new KeyboardEvent(w,{key:k,code:k,keyCode:c,which:c,bubbles:true,cancelable:true})); });
      }
      function send(type,k){
        var X=up?x:innerWidth/2+go*far*(0.5-k), Y=up?innerHeight/2+go*far*(0.5-k):y;
        var one=new Touch({identifier:7,target:start,clientX:X,clientY:Y,pageX:X+scrollX,pageY:Y+scrollY,screenX:X,screenY:Y,radiusX:9,radiusY:9,force:1});
        var on=type==='touchend'?[]:[one];
        if(!start.dispatchEvent(new TouchEvent(type,{bubbles:true,cancelable:true,composed:true,touches:on,targetTouches:on,changedTouches:[one]}))) heard=true;
      }
      try{
        var i=0; send('touchstart',0);
        var timer=setInterval(function(){
          if(++i<=10){ send('touchmove',i/10); return; }
          clearInterval(timer); send('touchend',1);
          setTimeout(function(){
            var b=start.getBoundingClientRect();
            if(!heard&&start.isConnected&&Math.hypot(b.top-seen.top,b.left-seen.left)<8) key();
          },280);
        },14);
        return 'touch';
      }catch(e){ key(); return 'key'; }
    })
    """

    /// Films stay in the page. A film without "playsinline" (all of TikTok's page for computers) takes the whole
    /// phone when it is played on an iPhone, and one picture over both eyes is useless in the goggles.
    static let stay = """
    (function(){
      if(window.__vrStay) return; window.__vrStay=true;
      var V=HTMLVideoElement.prototype, M=HTMLMediaElement.prototype, films=document.getElementsByTagName('video');
      function keep(v){
        try{ if(v.tagName==='VIDEO'&&!v.hasAttribute('playsinline')){ v.setAttribute('playsinline',''); v.setAttribute('webkit-playsinline',''); } }catch(e){}
      }
      function all(){ for(var i=0;i<films.length;i++) keep(films[i]); }
      var play=M.play, mode=V.webkitSetPresentationMode;
      try{ M.play=function(){ keep(this); return play.apply(this,arguments); }; }catch(e){}
      ['webkitEnterFullscreen','webkitEnterFullScreen'].forEach(function(name){ try{ V[name]=function(){}; }catch(e){} });
      if(mode) try{ V.webkitSetPresentationMode=function(to){ if(to==='inline') return mode.call(this,to); }; }catch(e){}
      try{ new MutationObserver(all).observe(document,{childList:true,subtree:true}); }catch(e){}
      all();
      // It has got out all the same: back into the page, and on with the film if it was playing.
      document.addEventListener('webkitbeginfullscreen',function(e){
        var v=e.target; v.__vrWasOn=!v.paused; keep(v);
        setTimeout(function(){ try{ v.webkitExitFullscreen(); }catch(x){} },0);
      },true);
      document.addEventListener('webkitendfullscreen',function(e){
        var v=e.target; if(!v.__vrWasOn) return; v.__vrWasOn=false;
        setTimeout(function(){ if(v.paused){ var p=v.play(); if(p&&p.catch) p.catch(function(){}); } },150);
      },true);
    })()
    """

    /// The film in the middle of the page: pages with many films have many of them.
    static let film = """
    (function(){
      var best=null,most=0;
      document.querySelectorAll('video').forEach(function(v){
        var b=v.getBoundingClientRect(), w=Math.min(b.right,innerWidth)-Math.max(b.left,0), h=Math.min(b.bottom,innerHeight)-Math.max(b.top,0);
        var see=Math.max(0,w)*Math.max(0,h)*(v.paused?1:1.5); if(see>most){most=see;best=v}
      });
      return best||document.querySelector('video');
    })()
    """

    /// Writes into the page's own fields: touch, opened, field, type, erase, enter. Each tells the field in use as JSON.
    static let keys = """
    (window.__vrKeys||(window.__vrKeys=(function(){
      var NONE='{"field":false}', last=null, quiet=false, sent=-1e9, before={active:null,boxes:[]}, modes=new Map(), secrets=new WeakSet();
      var cut=window.Intl&&Intl.Segmenter?new Intl.Segmenter():null, empty=new RegExp('['+String.fromCharCode(8203,8288,65279)+']','g'), hard=new RegExp(String.fromCharCode(160),'g');
      var SEARCH=/^q$|search|query|keyword|suche|поиск|искать|пошук|шукати/i;
      var SEND=/^(send|post|senden|absenden|posten|отправить|опубликовать|надіслати|відправити|опублікувати)$/i;
      var GO=/^(search|go|suche|suchen|поиск|найти|искать|пошук|знайти)$/i;
      var KNOWN='.btn-send.send,.btn-send.edit,[data-e2e="comment-post"]'; // Telegram, TikTok

      function letters(t){ return cut?Array.from(cut.segment(t),function(s){ return s.segment; }):Array.from(t); } // a whole emoji is one
      function plain(n){ return n.tagName==='INPUT'||n.tagName==='TEXTAREA'; }
      function get(n,name){ return n.getAttribute(name)||''; }
      function inner(n){ try{ return n.shadowRoot||(/^I?FRAME$/.test(n.tagName)?n.contentDocument:null); }catch(e){ return null; } }
      function alive(n){ return !!n&&n.isConnected&&!!n.ownerDocument.defaultView&&n.getClientRects().length>0&&getComputedStyle(n).visibility!=='hidden'; }

      // The text field this node is or lies in.
      function box(n){
        if(!n||n.nodeType!==1) return null;
        if(plain(n)) return n.disabled||n.readOnly||n.tagName==='INPUT'&&!/^(text|search|email|tel|url|number|password)$/.test(n.type)?null:n;
        if(!n.isContentEditable) return null;
        while(n.parentElement&&n.parentElement.isContentEditable) n=n.parentElement;
        return n;
      }
      function boxes(root){
        var out=[];
        (function walk(r){
          r.querySelectorAll('input,textarea,[contenteditable]').forEach(function(n){ n=box(n); if(n&&out.indexOf(n)<0&&alive(n)) out.push(n); });
          r.querySelectorAll('*').forEach(function(n){ if(n.shadowRoot) walk(n.shadowRoot); });
        })(root);
        return out;
      }
      function active(){
        var n=document.activeElement;
        for(var r;n&&(r=inner(n))&&r.activeElement;) n=r.activeElement;
        return box(n);
      }
      function now(){ var n=active(); if(alive(n)) return last=n; return alive(last)?last:null; }

      function words(n){
        if(plain(n)) return n.value;
        var t='', w=n.ownerDocument.createTreeWalker(n,5), m;
        while(m=w.nextNode()){
          if(m.nodeType===3) t+=m.data;
          else if(m.tagName==='IMG') t+=m.alt; // emoji as pictures
          else if(t&&(m.tagName==='BR'?m.nextSibling:/^(P|DIV)$/.test(m.tagName))) t+=' ';
        }
        return t.replace(empty,'').replace(hard,' ');
      }
      function secret(n){ // also when the page's eye button shows the password
        if(plain(n)&&(n.type==='password'||/passw/i.test([n.autocomplete,n.name,n.id].join(' '))||/disc|circle|square/.test(getComputedStyle(n).webkitTextSecurity||''))) secrets.add(n);
        return secrets.has(n);
      }
      function search(n){
        var hint=get(n,'enterkeyhint'), role=get(n,'role'), f=n.closest('form,[role=search]');
        if(hint&&hint!=='search'&&hint!=='go') return false;
        if(hint==='search'||n.type==='search'||role==='searchbox'||plain(n)&&role==='combobox'||f&&get(f,'role')==='search') return true;
        return [n.id,n.className,n.name,n.placeholder,get(n,'aria-label'),get(n,'data-e2e'),get(n,'data-placeholder'),n.tagName==='INPUT'&&f?get(f,'action'):''].some(function(s){ return SEARCH.test(s||''); });
      }
      function hint(n){
        var by=get(n,'aria-labelledby'), named=by&&n.getRootNode().getElementById(by.split(' ')[0]), p=n.parentElement, m;
        var t=n.placeholder||get(n,'aria-placeholder')||get(n,'data-placeholder')||named&&named.textContent||get(n,'aria-label')||n.labels&&n.labels[0]&&n.labels[0].textContent;
        if(!t&&!plain(n)) for(var i=0;i<2&&p&&!t;i++,p=p.parentElement){ m=p.querySelector('[class*=laceholder]'); if(m&&!n.contains(m)) t=m.textContent; }
        return (t||'').trim().slice(0,60);
      }
      function state(){
        var a=active(); modes.forEach(function(v,m){ if(m!==a) loud(m); });
        var n=now(); if(!n) return NONE;
        var l=letters(words(n)), hid=secret(n), o={field:true,hint:hint(n),secret:hid,search:!hid&&search(n),count:l.length};
        if(!hid) o.text=l.slice(-60).join('');
        return JSON.stringify(o);
      }

      // Keeps the system's keyboard away while a field is ours, and gives it back when the field loses the focus or a real finger comes.
      function hush(n){
        if(!n||modes.has(n)) return;
        modes.set(n,n.getAttribute('inputmode')); n.setAttribute('inputmode','none');
        n.addEventListener('blur',function(){ loud(n); },{once:true});
      }
      function loud(n){
        if(!modes.has(n)) return;
        var v=modes.get(n); modes.delete(n);
        if(v===null) n.removeAttribute('inputmode'); else n.setAttribute('inputmode',v);
      }
      addEventListener('focus',function(e){ if(quiet) hush(box(e.composedPath()[0])); },true);
      ['touchstart','pointerdown'].forEach(function(w){
        addEventListener(w,function(e){ if(e.isTrusted){ quiet=false; modes.forEach(function(v,n){ loud(n); }); } },{capture:true,passive:true});
      });

      function toEnd(n){
        var d=n.ownerDocument, s=d.getSelection(), at=n, c;
        if(plain(n)){ try{ n.setSelectionRange(n.value.length,n.value.length); }catch(e){ s.modify('move','forward','lineboundary'); } return; } // email, number
        while((c=at.lastChild)&&(c.nodeType===3||c.nodeType===1&&c.isContentEditable&&!/^(IMG|BR|VIDEO|CANVAS)$/.test(c.tagName))) at=c;
        s.collapse(at,at.nodeType===3?at.data.length:at.childNodes.length-(c&&c.tagName==='BR'?1:0));
        d.dispatchEvent(new Event('selectionchange')); // editors learn it at once
      }
      function take(n){
        quiet=true; hush(n); last=n;
        if(active()===n) return;
        var heard=false, hear=function(){ heard=true; };
        n.addEventListener('focus',hear); n.focus({preventScroll:true}); n.removeEventListener('focus',hear);
        // A page that is not in front may get no event, and editors wait for it.
        if(!heard&&active()===n) ['focus','focusin'].forEach(function(w){ n.dispatchEvent(new FocusEvent(w,{bubbles:w==='focusin',composed:true})); });
        toEnd(n);
      }
      function ready(){ var n=now(); if(n) take(n); return n; }

      function tap(e,x,y,f){
        var o={bubbles:true,cancelable:true,composed:true,clientX:x,clientY:y,view:e.ownerDocument.defaultView};
        ['pointerdown','mousedown','pointerup','mouseup','click'].forEach(function(n){
          var go=e.dispatchEvent(n[0]=='p' ? new PointerEvent(n,o) : new MouseEvent(n,o));
          if(f&&go&&n==='mousedown') take(f); // where a browser does it
        });
      }
      function touch(x,y){
        var e=document.elementFromPoint(x,y); if(!e) return NONE;
        var n=e, X=x, Y=y, r, m, f, l;
        while(r=inner(n)){
          if(r.nodeType===9){ var b=n.getBoundingClientRect(); X-=b.left+n.clientLeft; Y-=b.top+n.clientTop; }
          m=r.elementFromPoint(X,Y); if(!m||!r.contains(m)) break; n=m;
        }
        f=box(n); var own=!!f;
        if(!f&&(l=n.closest('label'))) f=box(l.control);
        if(!f&&!n.closest('a,button,[role=button]')){ // the frame around one field
          l=boxes(n); if(l.length===1&&n.getBoundingClientRect().height<l[0].getBoundingClientRect().height+50) f=l[0];
        }
        before={active:active(),boxes:boxes(document)}; quiet=true; last=null;
        tap(n,X,Y,f); // the innermost thing, also inside a component or a frame
        if(!f) return NONE;
        m=active();
        if(alive(f)&&(!m||m===before.active)) take(f);
        return state();
      }
      // Has the last tap opened a field? The page may focus it itself; a new empty search field is focused here.
      function opened(){
        var a=active(), s;
        if(!alive(a)||a===before.active) a=boxes(document).filter(function(n){ return before.boxes.indexOf(n)<0&&search(n)&&!words(n); })[0];
        if(!a||a===before.active) return NONE;
        if(active()===a&&last!==a&&(plain(a)?a.selectionStart===a.selectionEnd:a.ownerDocument.getSelection().isCollapsed)) toEnd(a);
        take(a); return state();
      }

      function press(n,w,key,code){ // false: the page has done it itself
        return n.dispatchEvent(new KeyboardEvent(w,{key:key,code:key,keyCode:code,which:code,charCode:w==='keypress'?code:0,bubbles:true,cancelable:true,composed:true,view:n.ownerDocument.defaultView}));
      }
      // The browser's own editing. True: something came of it, by the browser or by the page.
      function edit(n,what,text){
        if(active()!==n) return false;
        var win=n.ownerDocument.defaultView, was=words(n), heard=false, hear=function(){ heard=true; };
        win.addEventListener('beforeinput',hear,true); win.addEventListener('input',hear,true);
        try{
          if(text&&/DraftEditor/.test(n.className)){ // TikTok's editor breaks when letters come past this event
            var e=n.ownerDocument.createEvent('TextEvent'); e.initTextEvent('textInput',true,true,win,text); heard=!n.dispatchEvent(e);
          }
          if(!heard&&words(n)===was) n.ownerDocument.execCommand(what,false,text);
        }catch(e){}
        win.removeEventListener('beforeinput',hear,true); win.removeEventListener('input',hear,true);
        return heard||words(n)!==was;
      }
      // When that is not to be had.
      function byHand(n,text,back){
        var d=n.ownerDocument, win=d.defaultView, s=d.getSelection();
        function tell(w){ return n.dispatchEvent(new win.InputEvent(w,{inputType:text?'insertText':'deleteContentBackward',data:text||null,bubbles:true,cancelable:w==='beforeinput',composed:true})); }
        if(!tell('beforeinput')) return;
        if(plain(n)){
          var v=n.value, a=n.selectionStart, b=n.selectionEnd; if(a===null) a=b=v.length;
          if(back&&a===b) a-=(letters(v.slice(0,a)).pop()||'').length;
          var next=v.slice(0,a)+text+v.slice(b);
          if(next===v||text&&n.maxLength>=0&&next.length>n.maxLength) return;
          Object.getOwnPropertyDescriptor(win[n.tagName==='INPUT'?'HTMLInputElement':'HTMLTextAreaElement'].prototype,'value').set.call(n,next); // past React's own setter
          try{ n.setSelectionRange(a+text.length,a+text.length); }catch(e){}
        }else{
          if(!s.rangeCount||!n.contains(s.anchorNode)) toEnd(n);
          if(back&&s.isCollapsed) s.modify('extend','backward','character');
          if(!s.rangeCount) return;
          var r=s.getRangeAt(0); r.deleteContents();
          if(text){ r.insertNode(d.createTextNode(text)); r.collapse(false); s.removeAllRanges(); s.addRange(r); }
        }
        tell('input');
      }

      function type(text){
        var n=ready();
        if(n&&text&&!edit(n,'insertText',text)) byHand(n,text,false);
        return state();
      }
      function erase(all){
        var n=ready(); if(!n||!words(n)) return state();
        if(all){
          if(plain(n)) n.select();
          else{ n.ownerDocument.getSelection().selectAllChildren(n); n.ownerDocument.dispatchEvent(new Event('selectionchange')); }
        }
        if(press(n,'keydown','Backspace',8)){
          if(plain(n)&&n.selectionStart!==null&&n.selectionStart===n.selectionEnd){
            var a=n.selectionStart; n.setSelectionRange(a-(letters(n.value.slice(0,a)).pop()||'').length,a);
          }
          if(!edit(n,'delete')) byHand(n,'',true);
        }
        press(n,'keyup','Backspace',8);
        return state();
      }

      // The nearest button that sends; for a search field the word beside it (TikTok has no other way).
      function button(n,known){
        var find=search(n), row=n.getBoundingClientRect();
        for(var p=n.parentElement,i=0;p&&i<10;p=p.parentElement,i++){
          var b=Array.from(p.querySelectorAll(known?KNOWN:find?'button,[role=button],a,span':'button,[role=button]')).filter(function(m){
            if(!alive(m)||m.disabled||get(m,'aria-disabled')==='true') return false;
            if(known) return true;
            var s=m.querySelector('[aria-label]'), c=m.getBoundingClientRect(), t=(get(m,'aria-label')||m.title||m.innerText||s&&get(s,'aria-label')||'').trim();
            return find?GO.test(t)&&c.left>=row.right-8&&c.top<row.bottom&&c.bottom>row.top:SEND.test(t);
          })[0];
          if(b) return b;
        }
        return null;
      }
      function push(b){ var r=b.getBoundingClientRect(); tap(b,r.left+r.width/2,r.top+r.height/2); }
      function enter(){
        var n=ready(), t=performance.now(); if(!n) return NONE;
        var was=words(n), url=location.href, win=n.ownerDocument.defaultView, done=false, b;
        if(!was.trim()||t-sent<700) return state(); // nothing to send, or just sent
        sent=t; last=null;
        if(!search(n)&&(b=button(n,true))){ push(b); return state(); } // Enter only breaks the line in Telegram on a phone
        function heard(){ done=true; }
        win.addEventListener('submit',heard,true);
        if(!press(n,'keydown','Enter',13)||!press(n,'keypress','Enter',13)) done=true;
        if(!press(n,'keyup','Enter',13)) done=true;
        // The page gets a moment to show that it has sent it.
        setTimeout(function(){
          win.removeEventListener('submit',heard,true);
          if(done||!n.isConnected||location.href!==url||words(n)!==was) return;
          var f=n.form||n.closest('form'), d;
          if(f){ // as a browser does: the form's first button, or the form
            d=Array.from(f.elements).filter(function(m){ return m.type==='submit'; })[0];
            if(!d) f.requestSubmit(); else if(!d.disabled) d.click();
          }else if(b=button(n)) push(b);
        },120);
        return state();
      }
      return {touch:touch,opened:opened,field:state,type:type,erase:erase,enter:enter};
    })()))
    """

    // BEGIN pull and tidy
    /// Closed fingers pull the page along: grab(x, y), pull(dx, dy), drop(speed x, speed y), all in points of the page.
    static let pull = """
    (window.__vrPull||(window.__vrPull=(function(){
      var s=null;
      function size(n,up){ return up?n.clientHeight:n.clientWidth; }
      function whole(n,up){ return up?n.scrollHeight:n.scrollWidth; }
      function above(n){ return n.parentElement||(n.getRootNode&&n.getRootNode().host)||null; }
      function goes(n,up){
        if(whole(n,up)-size(n,up)<8||size(n,up)<60) return false;
        var c=getComputedStyle(n), over=up?c.overflowY:c.overflowX;
        if(n!==document.scrollingElement) return /auto|scroll|overlay/.test(over);
        var b=getComputedStyle(document.body);
        return !(/hidden|clip/.test(over)||over==='visible'&&/hidden|clip/.test(up?b.overflowY:b.overflowX));
      }
      function more(n,up,go){ // is there still something that way?
        var p=up?n.scrollTop:n.scrollLeft, room=whole(n,up)-size(n,up);
        if(/reverse/.test(getComputedStyle(n).flexDirection)&&p<=0) p+=room;
        return go>0?p<room-3:p>3;
      }
      function hold(n,key){ // our own soft movement: the browser's snapping would pull against the finger
        if(n.__glide) n.__glide.stop();
        var snap=n.style.scrollSnapType, soft=n.style.scrollBehavior, kind=getComputedStyle(n).scrollSnapType, next=0, last=0;
        n.style.scrollSnapType='none'; n.style.scrollBehavior='auto';
        var me={n:n,key:key,snaps:!!kind&&kind!=='none',from:n[key],shown:n[key],goal:n[key]};
        function follow(){ me.shown+=(me.goal-me.shown)*0.5; n[key]=me.shown; next=requestAnimationFrame(follow); }
        me.stop=function(){ cancelAnimationFrame(next); clearTimeout(last); n.style.scrollSnapType=snap; n.style.scrollBehavior=soft; if(n.__glide===me) n.__glide=null; };
        me.glide=function(to,time){
          cancelAnimationFrame(next);
          var a=me.shown, t0=performance.now();
          function step(){ var k=Math.min(1,(performance.now()-t0)/time); n[key]=a+(to-a)*(1-Math.pow(1-k,3)); if(k<1) next=requestAnimationFrame(step); else me.stop(); }
          next=requestAnimationFrame(step);
          last=setTimeout(function(){ n[key]=to; me.stop(); },time+150); // also when the page skips its pictures
        };
        n.__glide=me;
        next=requestAnimationFrame(follow);
        return me;
      }
      function send(type,dx,dy){
        var X=s.x+dx, Y=s.y+dy, one=new Touch({identifier:7,target:s.e,clientX:X,clientY:Y,pageX:X+scrollX,pageY:Y+scrollY,screenX:X,screenY:Y,radiusX:9,radiusY:9,force:1});
        var on=type==='touchend'?[]:[one];
        if(!s.e.dispatchEvent(new TouchEvent(type,{bubbles:true,cancelable:true,composed:true,touches:on,targetTouches:on,changedTouches:[one]}))) s.heard=true;
      }
      function key(up,go){
        var k=up?(go>0?'ArrowDown':'ArrowUp'):(go>0?'ArrowRight':'ArrowLeft'), c={ArrowLeft:37,ArrowUp:38,ArrowRight:39,ArrowDown:40}[k];
        ['keydown','keyup'].forEach(function(w){ (document.activeElement||document.body).dispatchEvent(new KeyboardEvent(w,{key:k,code:k,keyCode:c,which:c,bubbles:true,cancelable:true})); });
      }

      // The fingers have closed on the page here.
      function grab(x,y){
        if(s) drop(0,0);
        s={e:document.elementFromPoint(x,y)||document.body,x:x,y:y,dx:0,dy:0,mode:'',heard:false};
        return s.e.tagName;
      }
      // They are this far from there now.
      function pull(dx,dy){
        if(!s) return '';
        s.dx=dx; s.dy=dy;
        if(!s.mode){
          if(Math.max(Math.abs(dx),Math.abs(dy))<8) return '';
          s.up=Math.abs(dy)>=Math.abs(dx);
          var go=(s.up?dy:dx)<0?1:-1, n=s.e;
          while(n&&!(goes(n,s.up)&&more(n,s.up,go))) n=above(n);
          if(n){ s.mode='scroll'; s.held=hold(n,s.up?'scrollTop':'scrollLeft'); }
          else try{ s.seen=s.e.getBoundingClientRect(); s.mode='touch'; send('touchstart',0,0); }catch(e){ s.mode='key'; }
        }
        if(s.mode==='scroll') s.held.goal=s.held.from-(s.up?dy:dx);
        if(s.mode==='touch') send('touchmove',s.up?0:dx,s.up?dy:0); // straight: a crooked finger would open something else
        return s.mode;
      }
      // They have opened. vx, vy: how quick they were, in points a second.
      function drop(vx,vy){
        if(!s) return '';
        var me=s, up=me.up, way=up?me.dy:me.dx, v=-(up?vy:vx), mode=me.mode;
        if(mode==='scroll'){
          var h=me.held, n=h.n, part=size(n,up), by=h.goal-h.from;
          if(h.snaps){ // exactly to the next film, or back
            var go=Math.abs(v)>250?Math.sign(v):Math.abs(by)>part*0.12?Math.sign(by):0, to=h.from;
            if(by*go<0) go=0; // the hand went back: changed your mind
            if(go){
              var row=n; while(row.children.length===1) row=row.children[0];
              var zero=n===document.scrollingElement?0:(up?n.getBoundingClientRect().top:n.getBoundingClientRect().left), best=null;
              for(var i=0;i<row.children.length;i++){
                var b=row.children[i].getBoundingClientRect(), d=(up?b.top:b.left)-zero+n[h.key]-h.from;
                if((up?b.height:b.width)>part*0.3&&d*go>part*0.2&&(best===null||Math.abs(d)<Math.abs(best))) best=d;
              }
              to=h.from+(best===null?go*part:best);
            }
            h.glide(to,300);
          }else h.glide(h.goal+Math.max(-part*2,Math.min(part*2,v*0.4)),Math.abs(v)>80?750:160);
        }
        if(mode==='touch'){
          send('touchend',up?0:me.dx,up?me.dy:0);
          setTimeout(function(){
            var b=me.e.getBoundingClientRect();
            if(!me.heard&&me.e.isConnected&&Math.abs(way)>50&&Math.hypot(b.top-me.seen.top,b.left-me.seen.left)<8) key(up,way<0?1:-1);
          },320);
        }
        if(mode==='key'&&Math.abs(way)>50) key(up,way<0?1:-1);
        s=null;
        return mode;
      }
      return {grab:grab,pull:pull,drop:drop};
    })()))
    """

    /// Sites put a window "open this in our app" over everything, and its only button leads out of here. Those windows go.
    static let tidy = """
    (function(){
      var ours=/(^|[.])(tiktok|instagram|facebook|youtube|twitch|x|soundcloud|google)[.](com|tv)$/;
      if(window.__vrTidy||window!==window.top||!ours.test(location.hostname)) return; window.__vrTidy=true;
      var names='(tiktok|instagram|facebook|twitch|soundcloud|youtube|gmail|x)';
      var open=new RegExp('^(открыть (в )?(приложени[еия]|'+names+')( '+names+')?|(установить|скачать) приложение|(open|use|get|view|continue|watch) (in |on )?(the )?('+names+' )?app|(open|get) (in )?'+names+'|(in (der )?)?('+names+'[- ])?app (öffnen|nutzen|verwenden|holen)|'+names+' öffnen|(in (der )?)?app öffnen|відкрити (в |у )?(застосун(ок|ку)|'+names+'))$','i');
      var later=/^(не сейчас|позже|не интересует|остаться в браузере|продолжить в (браузере|веб-версии)|not now|maybe later|no,? thanks|(i.?m |i am )?not interested|(stay|continue) (in|on|with) (the )?(mobile )?(browser|web|website|site)|jetzt nicht|nicht jetzt|später|nein,? danke|kein interesse|(im|mit dem) browser (bleiben|fortfahren)|weiter im browser|не зараз|пізніше|залишитися в браузері)$/i;
      var known='section[data-e2e=bottom-cta-container],.smart-kap-popup__confirm,[data-e2e=fyp-launch-popup-confirm],[data-key-interaction=cta_open_app],button[class*=ButtonCTAOpenApp]';
      function words(n){ return (n.innerText||n.getAttribute('aria-label')||'').replace(/ +/g,' ').trim(); }
      function shown(n){ return n.getClientRects().length>0; }
      // The outermost box that holds nothing but this.
      function whole(n){
        var most=words(n).length+170;
        for(var p=n.parentElement;p&&p!==document.body&&p!==document.documentElement;p=p.parentElement){
          if(p.querySelector('video,main,article,input,textarea,[role=main],[contenteditable]')||words(p).length>most) break;
          n=p;
        }
        return n;
      }
      var gone=[];
      function away(n){
        var b=whole(n); gone.push([b,(b.textContent||'').length]);
        b.style.setProperty('display','none','important');
        if(document.body.style.overflow==='hidden') document.body.style.overflow=''; // the page was locked under it
      }
      function look(){
        // The site itself has grown in a hidden box: show it again.
        gone=gone.filter(function(g){
          if(!g[0].querySelector('video,main,article,input,textarea,[role=main],[contenteditable]')&&(g[0].textContent||'').length<g[1]+300) return true;
          g[0].style.removeProperty('display'); return false;
        });
        document.querySelectorAll(known).forEach(function(n){ if(shown(n)) away(n); });
        var all=Array.prototype.filter.call(document.querySelectorAll('button,a,[role=button]'),function(n){ var l=(n.textContent||'').length; return l>2&&l<50; });
        all.forEach(function(n){
          if(!open.test(words(n))||!shown(n)) return;
          var box=whole(n), out=all.filter(function(m){ return box.contains(m)&&later.test(words(m)); })[0];
          if(out) out.click(); else away(n);
        });
      }
      var timer=0;
      function soon(){ if(!timer) timer=setTimeout(function(){ timer=0; try{ look(); }catch(e){} },700); }
      new MutationObserver(soon).observe(document.documentElement,{childList:true,subtree:true});
      soon();
    })()
    """

    /// What the finger would press lights up: at(x, y). spot(x, y) tells where to press, also when the finger is a little beside it.
    static let hover = """
    (window.__vrHover||(window.__vrHover=(function(){
      var PRESS='a[href],button,input,textarea,select,summary,label,[contenteditable=true],[contenteditable=""],[role=button],[role=link],[role=tab],[role=menuitem],[role=checkbox],[role=switch],[role=radio],[role=option],[role=textbox],[role=combobox],[onclick]';
      var now=null, host=null, ring=null, timer=0;
      function under(x,y){
        var n=document.elementFromPoint(x,y), m;
        while(n&&n.shadowRoot&&(m=n.shadowRoot.elementFromPoint(x,y))&&m!==n) n=m;
        return n;
      }
      function up(n){ return n.parentElement||(n.getRootNode&&n.getRootNode().host)||null; }
      function holds(a,n){ for(;n;n=up(n)) if(n===a) return true; return false; }
      function fits(n){ // a whole film or card is not worth a frame
        var b=n.getBoundingClientRect();
        return b.width>3&&b.height>3&&b.width*b.height<innerWidth*innerHeight*0.4;
      }
      function thing(x,y){
        if(x<0||y<0||x>=innerWidth||y>=innerHeight) return null;
        var first=under(x,y), n, last=null;
        for(n=first;n&&n!==document.body;n=up(n)) if(n.matches&&n.matches(PRESS)) return fits(n)?n:null;
        // Things that are buttons only by their looks: the outermost one with the hand as its pointer.
        for(n=first;n&&n!==document.body&&getComputedStyle(n).cursor==='pointer';n=up(n)) if(fits(n)) last=n;
        return last;
      }
      function off(n,x,y){ // how far beside it
        var b=n.getBoundingClientRect();
        return Math.hypot(Math.max(b.left-x,0,x-b.right),Math.max(b.top-y,0,y-b.bottom));
      }
      function choose(x,y){
        var reach=innerWidth*(innerWidth>innerHeight?0.022:0.04), n=thing(x,y), best=null, least=reach;
        if(n) return n;
        if(now&&now.isConnected&&fits(now)&&off(now,x,y)<reach*1.3) return now;
        [0.5,1].forEach(function(part){
          for(var i=0;i<8;i++){
            var a=i*Math.PI/4, m=thing(x+Math.cos(a)*reach*part,y+Math.sin(a)*reach*part), d=m?off(m,x,y):1e9;
            if(d<least){ least=d; best=m; }
          }
        });
        return best;
      }
      function draw(){
        if(!now||!now.isConnected){ if(ring) ring.style.opacity=0; return; }
        if(!host||!host.isConnected){
          host=document.createElement('div');
          host.style.cssText='all:initial;position:fixed;left:0;top:0;width:0;height:0;z-index:2147483646;pointer-events:none';
          ring=document.createElement('div');
          ring.style.cssText='position:fixed;left:0;top:0;opacity:0;box-sizing:border-box;pointer-events:none;background:rgba(150,190,255,.18);box-shadow:0 0 0 3px rgba(255,255,255,.95),0 0 0 5px rgba(20,60,150,.6);transition:opacity .12s';
          host.attachShadow({mode:'closed'}).appendChild(ring);
          document.documentElement.appendChild(host);
        }
        var b=now.getBoundingClientRect(), l=Math.max(4,b.left-2), t=Math.max(4,b.top-2), r=Math.min(innerWidth-4,b.right+2), d=Math.min(innerHeight-4,b.bottom+2);
        var round=parseFloat(getComputedStyle(now).borderTopLeftRadius)||0, s=ring.style;
        s.transform='translate('+l+'px,'+t+'px)'; s.width=Math.max(0,r-l)+'px'; s.height=Math.max(0,d-t)+'px';
        s.borderRadius=Math.max(7,Math.min(round+2,(d-t)/2))+'px';
        s.opacity=1;
      }
      function away(){ clearTimeout(timer); now=null; if(ring) ring.style.opacity=0; }
      return {
        // The finger is here. 1: something lights up.
        at:function(x,y){
          now=choose(x,y); draw();
          clearTimeout(timer); timer=setTimeout(away,600);
          return now?2:1;
        },
        // Where to press when the finger is here: into what lights up, also when it is a little beside it.
        spot:function(x,y){
          var n=choose(x,y), b, w, h, best=[x,y];
          if(!n) return best;
          now=n; draw();
          if(holds(n,under(x,y))) return best;
          b=n.getBoundingClientRect(); w=Math.min(8,b.width/2); h=Math.min(8,b.height/2);
          [[Math.min(b.right-w,Math.max(b.left+w,x)),Math.min(b.bottom-h,Math.max(b.top+h,y))],[b.left+b.width/2,b.top+b.height/2]].some(function(p){
            if(!holds(n,under(p[0],p[1]))) return false;
            best=p; return true;
          });
          return best;
        },
        off:away
      };
    })()))
    """

    /// Numbers on everything that can be pressed: show(), place(number), find(words), hide().
    static let marks = """
    (window.__vrMarks||(window.__vrMarks=(function(){
      var NATIVE='a[href],button,input,select,textarea,summary,area[href]';
      var STRONG=NATIVE+',label,[contenteditable=""],[contenteditable=true],'+'button link tab menuitem menuitemcheckbox menuitemradio checkbox radio switch option combobox searchbox textbox slider treeitem'.split(' ').map(function(r){ return '[role='+r+']'; }).join(',');
      var ALL=STRONG+',[onclick],[tabindex]';
      var SPOTS=[[0.5,0.5],[0.5,0.25],[0.5,0.75],[0.25,0.5],[0.75,0.5],[0.15,0.15],[0.85,0.15],[0.15,0.85],[0.85,0.85],[0.5,0.08],[0.5,0.92],[0.06,0.5],[0.94,0.5]];
      var LINE=String.fromCharCode(10), GAPS=new RegExp('['+String.fromCharCode(9,10,13,32,160,8203,8288)+']+','g');
      var LIFE=40000, REST=4000; // a number is not given to another thing at once: it may be on the person's lips

      function get(n,name){ return n.getAttribute&&n.getAttribute(name)||''; }
      function up(n){ var r=n.assignedSlot||n.parentElement; return r||(r=n.getRootNode())&&r.host||null; }
      function inner(n){ try{ return n.shadowRoot||(/^I?FRAME$/.test(n.tagName)?n.contentDocument:null); }catch(e){ return null; } }
      function holds(a,n){ for(;n;n=up(n)) if(n===a) return true; return false; }
      function area(b){ return Math.max(0,b.right-b.left)*Math.max(0,b.bottom-b.top); }
      function clean(s){ return (s||'').replace(GAPS,' ').trim(); }
      function field(n){ return /^(INPUT|TEXTAREA)$/.test(n.tagName)&&!/^(button|submit|reset|image|checkbox|radio|file|range|color)$/.test(n.type)||n.isContentEditable; }

      // The innermost element at this place of the screen, also in shadow roots and in frames of the same site.
      function at(x,y){
        var n=document.elementFromPoint(x,y), r, m, b;
        while(n&&(r=inner(n))){
          if(r.nodeType===9){ b=n.getBoundingClientRect(); x-=b.left+n.clientLeft; y-=b.top+n.clientTop; }
          m=r.elementFromPoint(x,y); if(!m||m===n||!r.contains(m)) break; n=m;
        }
        return n;
      }
      // Where the window of an element begins on the screen, and what of it can be seen.
      function view(w){
        if(w===window) return {x:0,y:0,l:0,t:0,r:innerWidth,b:innerHeight};
        var f=w.frameElement, v=view(f.ownerDocument.defaultView), b=f.getBoundingClientRect(), x=v.x+b.left+f.clientLeft, y=v.y+b.top+f.clientTop;
        return {x:x,y:y,l:Math.max(v.l,x),t:Math.max(v.t,y),r:Math.min(v.r,x+f.clientWidth),b:Math.min(v.b,y+f.clientHeight)};
      }
      // The visible pieces of a thing, the biggest first: a link may run over two lines.
      function pieces(n){
        var v=view(n.ownerDocument.defaultView), out=[], b=n.getBoundingClientRect();
        function add(m){
          Array.prototype.slice.call(m.getClientRects(),0,8).forEach(function(c){
            var p={left:Math.max(v.l,c.left+v.x),top:Math.max(v.t,c.top+v.y),right:Math.min(v.r,c.right+v.x),bottom:Math.min(v.b,c.bottom+v.y)};
            if(p.right-p.left>=8&&p.bottom-p.top>=8) out.push(p);
          });
        }
        add(n);
        if(b.width<8||b.height<8||/^(inline|contents)$/.test(getComputedStyle(n).display)) Array.prototype.slice.call(n.querySelectorAll('img,svg,video,canvas,div,span,p,h1,h2,h3,h4'),0,14).forEach(add);
        return out.sort(function(a,c){ return area(c)-area(a); });
      }
      function near(n){ // quick: is it about on the screen?
        var b=n.getBoundingClientRect(), v;
        if(b.width<8||b.height<8) return !!n.firstElementChild&&pieces(n).length>0;
        v=view(n.ownerDocument.defaultView);
        return b.right+v.x>v.l+7&&b.left+v.x<v.r-7&&b.bottom+v.y>v.t+7&&b.top+v.y<v.b-7;
      }
      function clear(n){ var o=1; for(;n&&o>0.1;n=up(n)) o*=parseFloat(getComputedStyle(n).opacity); return o<=0.1; }

      function can(n){
        if(n===document.body||n===document.documentElement||n.disabled||get(n,'aria-disabled')==='true'||n.type==='hidden'||!near(n)) return false;
        if(n.tagName==='LABEL') return !!n.control&&!n.control.disabled&&/^(checkbox|radio|file)$/.test(n.control.type);
        return n.matches(STRONG)||n.hasAttribute('onclick')||getComputedStyle(n).cursor==='pointer';
      }

      function names(n){
        var out=[], by=get(n,'aria-labelledby'), t;
        function add(s){ s=clean(s).slice(0,240); if(s&&out.indexOf(s)<0) out.push(s); }
        add(get(n,'aria-label'));
        if(by) add(by.split(' ').map(function(i){ var m=i&&n.getRootNode().getElementById(i); return m?m.textContent:''; }).join(' '));
        add(n.placeholder||get(n,'aria-placeholder')||get(n,'data-placeholder'));
        if(/^(INPUT|TEXTAREA|SELECT)$/.test(n.tagName)){
          Array.prototype.forEach.call(n.labels||[],function(l){ add(l.innerText); });
          if(n.tagName==='SELECT') add(n.selectedOptions[0]&&n.selectedOptions[0].text); else if(!/^(password|checkbox|radio)$/.test(n.type)) add(n.value);
          add(n.alt);
        }else{
          t=n.innerText||''; if(!t.trim()&&n.shadowRoot) t=Array.prototype.map.call(n.shadowRoot.children,function(c){ return /^(STYLE|SCRIPT)$/.test(c.tagName)?'':c.innerText||''; }).join(' ');
          n.querySelectorAll('slot').forEach(function(s){ s.assignedNodes().forEach(function(m){ t+=' '+(m.innerText||m.textContent||''); }); });
          add(t); if(t.indexOf(LINE)>=0) t.split(LINE).slice(0,12).forEach(add);
          n.querySelectorAll('img[alt],[aria-label],[title],svg title').forEach(function(m,i){ if(i<6) add(m.tagName==='title'?m.textContent:get(m,'aria-label')||get(m,'alt')||get(m,'title')); });
        }
        add(get(n,'title'));
        return out;
      }
      function called(it){ if(!it.names) it.names=names(it.n); return it.names; }

      // Everything on the screen that can be pressed, in reading order.
      function scan(){
        var W=innerWidth, H=innerHeight, raw=[], films=[], map=new Map(), list;
        (function walk(root){
          root.querySelectorAll(ALL).forEach(function(n){ if(can(n)) raw.push(n); });
          root.querySelectorAll('*').forEach(function(n){
            if(n.tagName==='VIDEO') films.push(n);
            else if(n.shadowRoot||n.tagName==='IFRAME'&&near(n)){ var r=inner(n); if(r) walk(r); }
          });
        })(document);
        function put(n){
          var b=n.getBoundingClientRect();
          map.set(n,{n:n,strong:n.matches(STRONG),native:n.matches(NATIVE),size:Math.max(1,b.width*b.height),href:typeof n.href==='string'&&!/^javascript:|#$/.test(n.href)?n.href:''});
        }
        raw.forEach(put);
        function own(d){ for(var it;d;d=up(d)) if(it=map.get(d)){ while(it.to) it=it.to; return it; } return null; }

        // Things the page has made pressable by a script alone: only the hand over them tells.
        var gap=Math.max(20,Math.sqrt(W*H/450)), known=new Set();
        for(var y=gap/2;y<H;y+=gap) for(var x=gap/2;x<W;x+=gap){
          var d=at(x,y), p; if(!d||known.has(d)) continue; known.add(d);
          if(getComputedStyle(d).cursor!=='pointer'||own(d)) continue;
          while((p=up(d))&&p!==document.body&&p!==document.documentElement&&getComputedStyle(p).cursor==='pointer') d=p;
          if(d.getBoundingClientRect().width*d.getBoundingClientRect().height<W*H*0.8){ put(d); raw.push(d); }
        }

        // One thing in another.
        raw.forEach(function(n){
          var me=map.get(n), a=null; if(me.to) return;
          for(var p=up(n);p;p=up(p)){ a=map.get(p); if(a&&!a.to&&!a.gone) break; a=null; }
          if(!a) return;
          var mine=called(me)[0]||'', one=me.size>a.size*0.5||!!me.href&&me.href===a.href||!!mine&&mine===(called(a)[0]||'');
          if(!one&&a.strong) one=!me.strong||!me.native&&a.native||!mine;
          if(one){ if(a.native||!me.strong) me.to=a; else{ a.to=me; me.more=(me.more||[]).concat(called(a)); } }
          else if(!a.strong&&a.size>W*H*0.5) a.gone=true;
        });

        function spot(it,mine){
          var list=pieces(it.n).slice(0,4);
          for(var i=0;i<list.length;i++) for(var k=0;k<SPOTS.length;k++){
            var b=list[i], x=b.left+(b.right-b.left)*SPOTS[k][0], y=b.top+(b.bottom-b.top)*SPOTS[k][1], q;
            if(!mine(x,y)) continue;
            // Its corner may lie under a header: begin where it begins to be seen.
            if(!mine(b.left+4,b.top+4)){
              for(q=0;q<9;q++) if(mine(x,b.top+2+(y-b.top)*q/9)){ if(q) b.top+=(y-b.top)*q/9; break; }
              for(q=0;q<9;q++) if(mine(b.left+2+(x-b.left)*q/9,y)){ if(q) b.left+=(x-b.left)*q/9; break; }
            }
            if(b.right-b.left<8||b.bottom-b.top<8) continue;
            it.x=x; it.y=y; it.box=b; return true;
          }
          return false;
        }
        list=[];
        map.forEach(function(it){
          if(it.to||it.gone||!spot(it,function(x,y){ return own(at(x,y))===it; })) return;
          if(!/^(checkbox|radio|file)$/.test(it.n.type)&&clear(it.n)) return;
          list.push(it);
        });
        list=list.filter(function(it){ // a box to tick and its words
          var c=it.n.tagName==='LABEL'&&it.n.control, o=c&&map.get(c);
          if(o&&list.indexOf(o)>=0){ it.to=o; return false; } return true;
        });

        // Two links to one address in one card.
        function card(a,b){
          var p=a.box, q=b.box, dx=Math.max(p.left,q.left)-Math.min(p.right,q.right), dy=Math.max(p.top,q.top)-Math.min(p.bottom,q.bottom);
          if(dx<=48&&dy<=48) return true;
          for(var c=up(a.n);c&&!holds(c,b.n);) c=up(c);
          if(!c||/^(BODY|HTML|MAIN|NAV)$/.test(c.tagName)) return false;
          if(c.matches('article,li,[role=article],[role=listitem]')) return true;
          if(area(c.getBoundingClientRect())>W*H*0.45) return false;
          var to=new Set(); c.querySelectorAll('a[href]').forEach(function(l){ to.add(l.href); });
          return to.size<=4;
        }
        var byHref=new Map();
        list.forEach(function(it){ if(it.href){ if(!byHref.has(it.href)) byHref.set(it.href,[]); byHref.get(it.href).push(it); } });
        byHref.forEach(function(l){
          l.sort(function(a,b){ return area(b.box)-area(a.box); });
          l.forEach(function(a,i){ if(!a.to) l.slice(i+1).forEach(function(b){ if(!b.to&&card(a,b)){ b.to=a; a.more=(a.more||[]).concat(called(b)); } }); });
        });
        list=order(list.filter(function(it){ return !it.to; }));

        var last=[];
        films.forEach(function(v){
          var b=pieces(v)[0], it={n:v,video:true,strong:true,href:'',names:[clean(get(v,'aria-label')||get(v,'title'))||'видео']}, o;
          if(!b||b.right-b.left<60||b.bottom-b.top<40) return;
          o=own(at((b.left+b.right)/2,(b.top+b.bottom)/2));
          if(o&&o.box&&area(o.box)>area(b)*0.5){ o.more=(o.more||[]).concat('видео'); return; }
          if(spot(it,function(x,y){
            var d=at(x,y), most=area(v.getBoundingClientRect())*2.2, o=own(d); if(!d||o&&!o.gone) return false;
            for(var i=0;d&&i<8;i++,d=up(d)) if(holds(d,v)) return area(d.getBoundingClientRect())<=most;
            return false;
          })) last.push(it);
        });
        list=list.concat(order(last));
        list.forEach(function(it){
          if(it.more) called(it).push.apply(it.names,it.more.filter(function(s){ return it.names.indexOf(s)<0; }));
          var w=called(it).filter(function(s){ return /[^ -@]{2}/.test(s); })[0]||titled(it.n)||it.names[0]||(field(it.n)?'поле':it.n.tagName.toLowerCase());
          it.what=w.length>40?w.slice(0,39).trim()+'…':w;
          it.key=it.n.tagName+'|'+it.href+'|'+(field(it.n)?'':it.what.replace(/[0-9.,:]+/g,''));
        });
        return list;
      }
      function titled(n){ var h=hints(n).filter(function(w){ return w[0]==='#'; })[0]; return h?TITLES[+h.slice(1)]:''; }
      function order(list){
        var rows=[];
        list.sort(function(a,b){ return a.box.top-b.box.top||a.box.left-b.box.left; }).forEach(function(it){
          var b=it.box, h=b.bottom-b.top, row=rows[rows.length-1];
          if(row){
            var c=row[0].box, k=c.bottom-c.top;
            if(b.top-c.top<10||h<80&&k<80&&Math.abs(b.top+h/2-c.top-k/2)<Math.min(h,k)/2){ row.push(it); return; }
          }
          rows.push([it]);
        });
        return [].concat.apply([],rows.map(function(r){ return r.sort(function(a,b){ return a.box.left-b.box.left||a.box.top-b.box.top; }); }));
      }

      // The numbers.
      var host=null, root=null, tags={}, slots={}, on=false, stamp=0, cost=0, timer=0, poll=0, end=0, watch=null, above='';

      function number(list,fresh){
        var now=Date.now(), k, no=1, left=[];
        if(fresh) slots={};
        list.forEach(function(it){ it.no=0; for(var k in slots) if(slots[k].n===it.n&&slots[k].key===it.key){ it.no=+k; break; } });
        list.forEach(function(it){ if(it.no) slots[it.no]=it; });
        var used={}; list.forEach(function(it){ used[it.no]=true; });
        for(k in slots) if(!used[k]) left.push(+k);
        list.forEach(function(it){ // the page has drawn the same thing anew
          if(it.no) return;
          left.some(function(k,i){
            var o=slots[k]; if(it.href?o.href!==it.href:o.key!==it.key||Math.hypot(o.box.left-it.box.left,o.box.top-it.box.top)>40) return false;
            left.splice(i,1); it.no=k; slots[k]=it; return true;
          });
        });
        left.forEach(function(k){ if(!slots[k].lost) slots[k].lost=now; else if(now-slots[k].lost>REST) delete slots[k]; });
        var films=list.filter(function(it){ return it.video; }).length, room=99-(fresh?films:0);
        list.forEach(function(it){
          if(it.no) return; if(it.video&&fresh) room=99;
          while(slots[no]) no++; if(no>room) return;
          it.no=no; slots[no]=it;
        });
      }
      function draw(list){
        var W=innerWidth, H=innerHeight, size=W>720?Math.min(30,17*W/720):Math.max(15,15+(W-360)/180), put=[], seen={};
        list.forEach(function(it){
          if(!it.no) return;
          var b=it.box, w=Math.round(size*(it.no>9?1.85:1.3)), h=Math.round(size*1.3), small=b.bottom-b.top<44, best=null, least=1/0;
          var x=b.left-w*(small?0.6:0.3), y=b.top-h*(small?0.62:0.3), r=b.right-w*0.5, u=b.bottom-h*0.6;
          [[x,y],[x,y+h*0.8],[b.left-w-1,b.top+(small?(b.bottom-b.top-h)/2:0)],[x+w+1,y],[x,y-h*0.6],[x,u],[r,y],[r,u],[x+w*2+2,y]].some(function(c){
            var l=Math.min(W-w-1,Math.max(1,c[0])), t=Math.min(H-h-1,Math.max(1,c[1])), over=0;
            put.forEach(function(q){ over+=Math.max(0,Math.min(l+w,q[0]+q[2])-Math.max(l,q[0]))*Math.max(0,Math.min(t+h,q[1]+q[3])-Math.max(t,q[1])); });
            if(over<least){ least=over; best=[l,t,w,h]; }
            return over<2;
          });
          put.push(best); seen[it.no]=true;
          var tag=tags[it.no];
          if(!tag){
            tag=tags[it.no]=document.createElement('b'); tag.textContent=it.no;
            tag.style.cssText='position:absolute;left:0;top:0;box-sizing:border-box;margin:0;text-align:center;white-space:nowrap;color:#fff;background:#050d24;border:1px solid rgba(255,255,255,.9);box-shadow:0 0 0 1px rgba(5,13,36,.8);border-radius:7px;font-family:-apple-system,system-ui,Arial,sans-serif;font-weight:800;letter-spacing:0';
            root.appendChild(tag);
          }
          tag.style.width=w+'px'; tag.style.height=h+'px'; tag.style.fontSize=size+'px'; tag.style.lineHeight=(h-2)+'px';
          tag.style.transform='translate('+Math.round(best[0])+'px,'+Math.round(best[1])+'px)';
        });
        for(var k in tags) if(!seen[k]){ tags[k].remove(); delete tags[k]; }
      }
      // Windows of the page may lie in the browser's topmost layer, above every z-index: go there too, and after them.
      function rise(){
        var now='';
        try{ now=document.querySelectorAll('dialog[open],:popover-open').length+(document.fullscreenElement?'f':'')+(host.matches(':popover-open')?'':'-'); }catch(e){}
        if(now===above) return;
        try{ if(host.matches(':popover-open')) host.hidePopover(); host.showPopover(); }catch(e){}
        try{ above=document.querySelectorAll('dialog[open],:popover-open').length+(document.fullscreenElement?'f':''); }catch(e){ above=now; }
      }
      function renew(fresh){
        var t=performance.now(), list=scan();
        number(list,fresh);
        if(on){ if(!host.isConnected) document.documentElement.appendChild(host); draw(list); rise(); }
        stamp=performance.now(); cost=stamp-t;
        return list;
      }
      function soon(){
        if(!on||timer) return;
        timer=setTimeout(function(){ timer=0; if(on) try{ renew(false); }catch(e){} },Math.max(30,Math.max(250,cost*6)-(performance.now()-stamp)));
      }
      function off(){
        on=false; clearTimeout(timer); clearInterval(poll); clearTimeout(end); timer=0;
        removeEventListener('scroll',soon,true); removeEventListener('resize',soon); if(watch) watch.disconnect();
        if(host) host.remove(); host=root=null; tags={}; above='';
      }
      function show(){
        off(); on=true;
        host=document.createElement('vr-marks'); root=host.attachShadow({mode:'open'});
        host.style.cssText='all:initial;position:fixed;left:0;top:0;right:0;bottom:0;width:100%;height:100%;max-width:none;max-height:none;margin:0;padding:0;border:0;background:none;color:#fff;overflow:hidden;display:block;visibility:visible;opacity:1;pointer-events:none;z-index:2147483647;contain:strict;direction:ltr;transform:none;filter:none'.replace(/;|$/g,'!important;');
        host.setAttribute('popover','manual'); host.setAttribute('aria-hidden','true');
        document.documentElement.appendChild(host);
        var count=renew(true).filter(function(it){ return it.no; }).length;
        addEventListener('scroll',soon,{capture:true,passive:true}); addEventListener('resize',soon);
        watch=new MutationObserver(soon);
        watch.observe(document.documentElement,{childList:true,subtree:true,attributes:true,attributeFilter:['class','style','hidden','open','disabled','href','aria-expanded','aria-hidden']});
        poll=setInterval(soon,1000);
        end=setTimeout(function(){ off(); end=setTimeout(function(){ slots={}; },REST); },LIFE); // the last word may still come
        return count;
      }
      function hide(){ off(); slots={}; }
      function tell(it){ return JSON.stringify({x:+(it.x/innerWidth).toFixed(5),y:+(it.y/innerHeight).toFixed(5),what:it.what}); }
      function place(no){
        no=Number(no); if(!slots[no]) return null;
        var it=renew(false).filter(function(it){ return it.no===no; })[0];
        return it?tell(it):null;
      }

      // Words. What means the same stands in one line.
      var SIGNS=new RegExp('['+String.fromCharCode(768)+'-'+String.fromCharCode(879)+']','g');
      function plain(s){ return s.normalize('NFD').replace(SIGNS,'').toLowerCase().replace(/ß/g,'ss').replace(/[^a-zа-яіїєґ0-9]+/g,' ').trim(); }
      function split(s){ s=plain(s); return s?s.split(' '):[]; }
      var BOOK=['войти,вход,залогиниться,авторизоваться,log in,login,sign in,signin,anmelden,einloggen,увійти',
        'регистрация,зарегистрироваться,создать аккаунт,создать учетную запись,sign up,signup,register,create account,registrieren,konto erstellen,реєстрація',
        'выйти,выход,log out,logout,sign out,abmelden,ausloggen,вийти',
        'далее,дальше,следующее,следующий,следующая,вперед,next,forward,weiter,nachste,nachster,nachstes,vor,далі',
        'назад,вернуться,предыдущее,предыдущий,предыдущая,back,go back,previous,prev,zuruck,vorherige,vorheriger',
        'закрыть,close,dismiss,schliessen,закрити',
        'поиск,искать,найти,search,find,suche,suchen,пошук,знайти',
        'отправить,отправка,send,submit,post,senden,absenden,abschicken,posten,надіслати',
        'комментарии,комментировать,комментарий,comments,comment,kommentare,kommentar,kommentieren,коментарі',
        'поделиться,share,teilen,поширити,поділитися',
        'подписаться,подписка,подпишись,follow,subscribe,abonnieren,folgen,підписатися',
        'отписаться,отменить подписку,unfollow,unsubscribe,deabonnieren,entfolgen',
        'лайк,мне нравится,нравится,понравилось,поставить лайк,like,gefallt mir,вподобати',
        'дизлайк,не нравится,не понравилось,dislike,gefallt mir nicht,mag ich nicht',
        'пропустить,skip,skip ad,skip ads,uberspringen,пропустити',
        'меню,menu,navigation menu,navigationsmenu,hamburger',
        'настройки,параметры,settings,preferences,einstellungen,налаштування',
        'профиль,мой профиль,аккаунт,profile,account,profil,konto,профіль',
        'главная,домой,главная страница,на главную,home,homepage,home page,startseite,головна',
        'принять,принять все,согласен,согласиться,разрешить,разрешить все,accept,accept all,agree,i agree,allow,allow all,akzeptieren,alle akzeptieren,annehmen,zustimmen,zulassen,прийняти',
        'отклонить,отклонить все,отказаться,reject,reject all,decline,decline all,deny,refuse,ablehnen,alle ablehnen,відхилити',
        'полный экран,на весь экран,полноэкранный режим,во весь экран,fullscreen,full screen,vollbild,vollbildmodus,повний екран',
        'еще,больше,показать еще,more,show more,see more,load more,mehr,mehr anzeigen,mehr laden,ще,більше',
        'подробнее,читать далее,learn more,read more,mehr erfahren,weiterlesen,детальніше',
        'сохранить,сохранение,save,speichern,sichern,зберегти',
        'отмена,отменить,cancel,abbrechen,скасувати','удалить,delete,remove,loschen,entfernen,видалити','добавить,add,hinzufugen,додати','изменить,редактировать,правка,edit,bearbeiten,редагувати',
        'скачать,загрузить,download,herunterladen,завантажити','ответить,reply,antworten,відповісти','показать,show,view,anzeigen,показати','открыть,open,offnen,відкрити','продолжить,continue,fortfahren,продовжити','готово,done,fertig',
        'играть,воспроизвести,смотреть,включить видео,play,watch,abspielen,ansehen,wiedergabe,відтворити','пауза,pause,pausieren',
        'выключить звук,без звука,mute,stumm,stummschalten','включить звук,звук,громкость,unmute,sound,volume,ton,lautstarke,stummschaltung aufheben',
        'субтитры,subtitles,captions,untertitel','язык,языки,language,languages,sprache,sprachen,мова','помощь,справка,help,support,hilfe,допомога',
        'корзина,cart,basket,shopping cart,warenkorb,кошик','купить,buy,buy now,kaufen,jetzt kaufen,купити','в корзину,добавить в корзину,add to cart,in den warenkorb','избранное,в избранное,favorites,favourites,bookmark,bookmarks,wishlist,favoriten,merkliste,lesezeichen',
        'уведомления,notifications,benachrichtigungen,mitteilungen,сповіщення','сообщения,сообщение,messages,message,inbox,nachrichten,nachricht,повідомлення','новости,news,nachrichten,новини','друзья,friends,freunde,друзі','рекомендации,для вас,for you,fur dich','подписки,following,subscriptions,abos,gefolgt','интересное,обзор,explore,discover,entdecken',
        'пароль,password,passwort,kennwort','почта,электронная почта,емейл,имейл,email,e mail,mail','имя пользователя,логин,username,user name,benutzername','имя,name,first name,vorname','телефон,номер телефона,phone,phone number,telefon,telefonnummer,handynummer',
        'видео,video,videos,відео','фото,фотографии,картинки,изображения,photo,photos,pictures,images,bilder,fotos','музыка,music,musik','карты,карта,maps,map,karte,karten','погода,weather,wetter','перевести,перевод,translate,translation,ubersetzen,ubersetzung','фильтр,фильтры,filter,filters','сортировка,сортировать,sort,sort by,sortieren','все,all,alle',
        'гугл,google','ютуб,ютьюб,youtube','тикток,тик ток,tiktok','инстаграм,instagram','фейсбук,facebook','телеграм,telegram','ватсап,whatsapp','твиттер,twitter','эпл,apple','саундклауд,soundcloud','спотифай,spotify','шортс,шорты,shorts','рилс,reels','википедия,wikipedia,вікіпедія']
        , TITLES=BOOK.map(function(l){ return l.split(',')[0]; });
      BOOK=BOOK.map(function(l){ return l.split(',').map(split).sort(function(a,b){ return b.length-a.length; }); });
      var SEARCH='#6', PASS='#'+BOOK.findIndex(function(g){ return g[0][0]==='пароль'||g[1][0]==='пароль'; });
      var ICONS=[['×✕✖✗╳⨯❌xXх','закрыть'],['‹←⟨<❮«','назад'],['›→⟩>❯»','далее'],['☰≡','меню'],['⋯…⋮•','еще'],['🔍🔎⌕','поиск'],['♥❤♡👍','лайк'],['⚙','настройки']];
      var EMPTY=' в на к с и по о об у за для через the a an to of for with by and via mit der die das den dem ein eine von zu zum zur im und fur ';
      var FILL=' нажми нажать нажмите нажимаи тапни ткни жми кликни клик открои откроите выбери выбрать перееди переити зайди включи пожалуиста кнопку кнопка кнопочку ссылку ссылка вкладку вкладка пункт поле значок иконку иконка надпись там где это этот эту слово press click tap button ';
      var ENDS=new Set(' ,а,я,о,е,и,ы,у,ю,ов,ев,еи,ам,ям,ах,ях,ами,ями,ом,ем,ои,ою,ею,ыи,ии,ая,яя,ое,ее,ые,ие,ого,его,ому,ему,ых,их,ым,им,ыми,ими,ью,ья,ть,ти,ать,ять,ить,еть,уть,ся,сь,ться,аться,яться,иться,еться,уться,усь,юсь,л,ла,ло,ли,ал,ала,ало,али,ил,ила,ило,или,ешь,ет,ете,ут,ют,ишь,ит,ите,ат,ят,аи,аите,ка,ки,ку,ек,ик,ика,ики,ику,кои,ке,ок,кам,ками,ках,ние,ния,нию,ение,ения,ению,ание,ания,анию,s,es,e,en,n,er'.split(',').map(function(s){ return s.trim(); }));
      function same(a,b){
        if(a===b) return true;
        if(a[0]!==b[0]) return false;
        var i=0; while(i<a.length&&a[i]===b[i]) i++;
        if(i<4) return false;
        var x=a.slice(i), y=b.slice(i);
        if(x==='ь'||y==='ь') return /^(|и|ю|ью|еи|ям|ях|ями)$/.test(x==='ь'?y:x); // «закрыть» is not «закрытый»
        return ENDS.has(x)&&ENDS.has(y);
      }
      // How a word sounds in Latin letters: names are spoken in Russian and written as they like.
      var FROM='абвгдежзиклмнопрстуфхцчшщъыьэюяіїєґ', TO='a,b,v,g,d,e,j,z,i,k,l,m,n,o,p,r,s,t,u,f,h,ts,ch,sh,sh,,i,,e,iu,ia,i,i,e,g'.split(','), heard=new Map();
      function sound(t){
        if(heard.has(t)) return heard.get(t);
        var s=/[а-я]/.test(t)?t.split('').map(function(c){ var i=FROM.indexOf(c); return i<0?c:TO[i]; }).join('')
          :t.replace(/ph/g,'f').replace(/th/g,'t').replace(/ck/g,'k').replace(/c([^h]|$)/g,'k$1').replace(/q/g,'k').replace(/w/g,'v').replace(/x/g,'ks').replace(/y/g,'i').replace(/oo|ou/g,'u').replace(/ee|ea/g,'i').replace(/e$/,'');
        s=s.split('').filter(function(c,i,a){ return c!==a[i-1]; }).join('');
        if(heard.size>4000) heard.clear(); heard.set(t,s); return s;
      }
      function alike(a,b){
        if(same(a,b)) return true;
        if(/[а-я]/.test(a)===/[а-я]/.test(b)||a[0]==='#'||b[0]==='#') return false;
        var p=sound(a), q=sound(b); if(p===q) return p.length>3;
        if(Math.min(p.length,q.length)<6||Math.abs(p.length-q.length)>1) return false;
        var i=0, j=0; while(i<p.length&&p[i]===q[i]) i++;
        while(j<Math.min(p.length,q.length)-i&&p[p.length-1-j]===q[q.length-1-j]) j++;
        return Math.max(p.length,q.length)-i-j<=1;
      }
      // The same words with the known ones made one: «войти через гугл» and "Sign in with Google" become equal.
      function common(t){
        var out=[];
        for(var i=0;i<t.length;){
          var best=0, which=-1;
          BOOK.forEach(function(g,k){ g.forEach(function(e){
            if(e.length+0.5<=best||i+e.length>t.length) return;
            for(var j=0;j<e.length&&same(e[j],t[i+j]);) j++;
            if(j===e.length&&(j+=e.every(function(w,z){ return w===t[i+z]; })?0.5:0)>best){ best=j; which=k; }
          }); });
          if(best){ out.push('#'+which); i+=Math.floor(best); }else{ out.push(t[i]); i++; }
        }
        return out;
      }
      function solid(t){ var o=t.filter(function(w){ return EMPTY.indexOf(' '+w+' ')<0; }); return o.length?o:t; }
      function denies(t){ return t.some(function(w){ return /^(не|not|nicht|kein|keine|dont)$/.test(w); }); }
      // How well the spoken words q fit the name t: 0...100.
      function fit(q,t){
        var i, j, extra;
        if(!q.length||!t.length) return 0;
        if(!q.some(function(w){ return /^[0-9]/.test(w); })){ var bare=t.filter(function(w){ return !/^[0-9]/.test(w); }); if(bare.length) t=bare; }
        extra=t.length-q.length;
        for(j=0;j<=extra;j++){
          for(i=0;i<q.length&&alike(q[i],t[j+i]);) i++;
          if(i===q.length) return !extra?(q.join(' ')===t.join(' ')?100:96):(j?66:84)-Math.min(22,extra*2);
        }
        var all=0, hit=0, first=false;
        q.forEach(function(w,k){ all+=w.length; if(t.some(function(z){ return alike(w,z); })){ hit+=w.length; if(!k) first=true; } });
        if(hit===all) return 58-Math.min(14,extra);
        if(hit/all>=0.7&&(first||q.length>3&&hit/all>=0.8)) return 52*hit/all-Math.min(4,Math.max(0,extra)/3);
        if(first&&extra<0&&hit/all>=0.4&&t.every(function(z){ return q.some(function(w){ return alike(w,z); }); })) return 48; // «войти в аккаунт» for "Войти"
        return 0;
      }
      // What the page's author calls it, for pictures without any words.
      var clues=new Map();
      function hints(n){
        var out=[n.type==='search'?'search':'',n.type==='password'?'password':'',n.type==='email'?'email':''];
        [n].concat(Array.prototype.slice.call(n.querySelectorAll('[data-e2e],svg,use,i,img,span[class]'),0,6)).forEach(function(m){
          ['data-e2e','data-testid','name','id','class','href','xlink:href'].forEach(function(a){ if(a!=='href'||m.tagName==='use') out.push(get(m,a).replace(/([a-z])([A-Z])/g,'$1 $2')); });
        });
        out=out.join(' '); if(!clues.has(out)){ if(clues.size>999) clues.clear(); clues.set(out,common(split(out))); }
        return clues.get(out);
      }
      function find(words){
        var full=split(words||''), bare=full.filter(function(w){ return FILL.indexOf(' '+w+' ')<0; }), asks=[full];
        if(!full.length) return null; if(bare.length&&bare.length<full.length) asks.push(bare);
        asks=asks.map(function(q){ var s=solid(q); return {q:s,c:solid(common(q)),no:denies(q)&&common(q).join('')[0]!=='#'}; });
        var found=[];
        scan().forEach(function(it){
          var n=it.n, own=called(it), best=0, button=/^(BUTTON|SUMMARY|INPUT)$/.test(n.tagName)||/^(button|tab|menuitem|switch|checkbox)$/.test(get(n,'role')), tick=/^(checkbox|radio)$/.test(n.type||get(n,'role'))||n.tagName==='LABEL', spoken=false;
          own.forEach(function(s,i){
            ICONS.forEach(function(g){ if(s.length<4&&s.split('').every(function(c){ return g[0].indexOf(c)>=0; })||s.length<4&&g[0].indexOf(s)>=0) if(button||!it.href) s=g[1]; });
            var raw=split(s), t=solid(raw), c=solid(common(raw)); if(/[a-zа-я][a-zа-я]/.test(t.join(' '))) spoken=true;
            asks.forEach(function(a){
              if(denies(c)!==denies(a.c)&&c.length<9) return;
              var p=fit(a.q,t), k=fit(a.c,c)-3, extra=c.length-a.c.length;
              if(k>p&&a.c.join().indexOf('#')>=0&&extra>(tick?0:button?9:k>60?4:2)) k=0; // a word like "home" in a headline is no button
              p=Math.max(p,k); if(!p) return;
              if(i&&raw.length>1) p-=1;
              if(button&&t.length<4) p+=3;
              if(a.c.join()===SEARCH&&field(n)&&c.indexOf(SEARCH)>=0) p=Math.max(p,98)+5; // the field itself, not the button beside it
              best=Math.max(best,p);
            });
          });
          if(!best&&!spoken){
            var h=hints(n);
            asks.forEach(function(a){ if(a.c.length===1&&a.c[0][0]==='#'&&h.indexOf(a.c[0])>=0) best=Math.max(best,56-Math.min(10,h.length/3)); });
          }
          if(best>=40) found.push({it:it,p:best});
        });
        found.sort(function(a,b){ return b.p-a.p; }); // equal ones stay in reading order
        if(!found.length) return null;
        // One word out of several long names: it could be any of them.
        if(found[0].p<56&&found.some(function(f,i){ return i&&found[0].p-f.p<2&&f.it.key!==found[0].it.key; })) return null;
        return tell(found[0].it);
      }
      return {show:show,hide:hide,place:place,find:find};
    })()))
    """

    /// The page goes on by itself: start(), stop().
    static let flow = """
    (window.__vrFlow||(window.__vrFlow=(function(){
      var me={on:false,speed:40,start:start,stop:stop,next:next};
      var REST=4000, LONG=60000, STILL=15000; // after a touch; a film without an end; a picture between films
      var mode='', n=null, frame=0, timer=0, last=0, quiet=0, pos=null, wrote=0, ended=0, mine=null, seen=null, tries=0, asked=0;

      function now(){ return performance.now(); }
      function up(m){ var r; return m.parentElement||(r=m.getRootNode())&&r.host||null; }
      function room(m){ return m.scrollHeight-m.clientHeight; }
      function goes(m){
        if(!m||room(m)<8||m.clientHeight<60) return false;
        var over=getComputedStyle(m).overflowY;
        if(m!==document.scrollingElement) return /auto|scroll|overlay/.test(over);
        return !(/hidden|clip/.test(over)||over==='visible'&&/hidden|clip/.test(getComputedStyle(document.body).overflowY));
      }
      function at(x,y){
        var m=document.elementFromPoint(x*innerWidth,y*innerHeight), d;
        while(m&&m.shadowRoot&&(d=m.shadowRoot.elementFromPoint(x*innerWidth,y*innerHeight))&&d!==m&&m.shadowRoot.contains(d)) m=d;
        return m;
      }
      // The scroller in the middle of the screen that passes the test.
      function middle(test){
        var spots=[[0.5,0.5],[0.5,0.3],[0.5,0.7],[0.3,0.5],[0.7,0.5]], m, page=document.scrollingElement;
        for(var i=0;i<spots.length;i++) for(m=at(spots[i][0],spots[i][1]);m;m=up(m)) if(m.clientHeight>=innerHeight*0.4&&goes(m)&&test(m)) return m;
        return goes(page)&&test(page)?page:null;
      }
      function any(m){ return room(m)-m.scrollTop>3; }
      function kids(m){ var row=m; while(row.children.length===1) row=row.children[0]; return Array.from(row.children); }
      function films(m){
        var kind=getComputedStyle(m).scrollSnapType;
        return !!kind&&/^(y|block|both)/.test(kind)&&!!m.querySelector('video')&&kids(m).some(function(k){ return k.getBoundingClientRect().height>m.clientHeight*0.5; });
      }
      function film(){
        var best=null, most=0;
        document.querySelectorAll('video').forEach(function(v){
          var b=v.getBoundingClientRect(), w=Math.min(b.right,innerWidth)-Math.max(b.left,0), h=Math.min(b.bottom,innerHeight)-Math.max(b.top,0);
          var see=w>0&&h>0?w*h:0; if(b.top<innerHeight/2&&b.bottom>innerHeight/2) see*=2; if(see>most){ most=see; best=v; }
        });
        return most>innerWidth*innerHeight*0.1?best:null;
      }
      function fills(v){
        if(!v) return false;
        var b=v.getBoundingClientRect(), w=Math.min(b.right,innerWidth)-Math.max(b.left,0), h=Math.min(b.bottom,innerHeight)-Math.max(b.top,0);
        return h>innerHeight*0.6&&w*h>innerWidth*innerHeight*0.5;
      }
      function look(){
        if(n=middle(films)) return 'films';
        if(fills(film())){
          n=middle(any);
          // Some pages move their films without a scroller: only the app's own swipe, or the arrow key, gets on there.
          if(n||me.next!==next||document.querySelectorAll('video').length>1||/shorts|reel|foryou/.test(location.pathname)) return 'films';
          return '';
        }
        return (n=middle(any))?'page':'';
      }

      // Swipes and pulls (see pull.js) take the scroller by its __glide and stop whoever holds it. So do we, and give way.
      function foreign(m){ return !!m&&!!m.__glide&&m.__glide!==mine; }
      function take(){
        var m=n, s=getComputedStyle(m), snap=m.style.scrollSnapType, soft=m.style.scrollBehavior, bound=s.scrollSnapType!=='none'||s.scrollBehavior==='smooth';
        if(bound){ m.style.scrollSnapType='none'; m.style.scrollBehavior='auto'; }
        mine=m.__glide={give:function(){ if(bound){ m.style.scrollSnapType=snap; m.style.scrollBehavior=soft; } if(m.__glide===this) m.__glide=null; mine=null; pos=null; },stop:function(){ this.give(); quiet=now()+REST; }};
        pos=wrote=m.scrollTop;
      }
      function touched(e){ if(e.isTrusted){ quiet=now()+REST; if(mine) mine.give(); } }

      function again(wait){
        cancelAnimationFrame(frame); clearTimeout(timer);
        if(!me.on) return;
        if(!wait) frame=requestAnimationFrame(step);
        timer=setTimeout(step,wait||120); // also when the page skips its pictures
      }
      function step(){
        var t=now(), dt=Math.min(250,t-last); last=t;
        if(!me.on) return;
        if(mode==='films'){ watch(t); again(250); return; }
        if(!n.isConnected||!goes(n)){ // the page has changed under us
          if(mine) mine.give(); var was=n; mode=look();
          if(!mode){ n=was; mode='page'; if(!ended) ended=t; if(t-ended>5000) stop(); again(500); return; }
          ended=0; again(250); return;
        }
        if(foreign(n)){ quiet=t+REST; mine=null; pos=null; }
        if(t<quiet){ again(100); return; }
        if(pos===null) take();
        if(Math.abs(n.scrollTop-wrote)>2){ mine.stop(); again(100); return; } // somebody else has moved it
        pos+=me.speed*dt/1000;
        n.scrollTop=pos; wrote=n.scrollTop; // Safari keeps whole points only: pos remembers the rest
        if(room(n)-wrote>1.5){ ended=0; again(); return; }
        pos=wrote; if(!ended) ended=t;
        if(t-ended>5000) stop(); else again(250); // more may still be loading
      }

      function watch(t){
        if(foreign(n)) quiet=t+REST;
        if(t<quiet){ if(seen) seen.last=seen.v?seen.v.currentTime:0; asked=0; return; }
        if(n&&n.__glide) return; // on its way
        var v=film(), src=v?v.currentSrc:'', at=v?v.currentTime:0;
        if(!seen||seen.v!==v||seen.src!==src){
          if(!v&&!(n&&n.isConnected&&films(n))){ mode=look()||'films'; if(mode==='page'){ seen=null; return; } }
          seen={v:v,src:src,since:t,tick:t,last:at,top:at,played:false}; tries=0; asked=0; return;
        }
        if(asked){ if(t-asked>2500){ if(tries>2) stop(); else on(t); } return; } // still the same film: the last one, or more is loading
        var all=v?v.duration:0, whole=isFinite(all)&&all>0?all:Math.max(2,seen.top); // some films do not tell their length
        var back=v&&at<seen.last-Math.min(0.5,whole*0.3)&&at<Math.max(1.5,whole*0.15)&&seen.top>=whole*0.6;
        if(v&&!v.paused) seen.played=true;
        if(v&&v.paused&&!v.ended&&seen.played) seen.since+=t-seen.tick; // the person has stopped it: wait too
        seen.tick=t; seen.last=at; seen.top=Math.max(seen.top,at);
        if(v?v.ended||back||t-seen.since>LONG:t-seen.since>STILL) on(t);
      }
      function on(t){ tries++; asked=t; try{ me.next(); }catch(e){} }

      // To the next film. "scroll" or "key" (no scroller here, the arrow key is sent), "" at the end.
      function next(){
        var m=n&&n.isConnected&&goes(n)?n:middle(films)||middle(any);
        if(!m){
          ['keydown','keyup'].forEach(function(w){ (document.activeElement||document.body).dispatchEvent(new KeyboardEvent(w,{key:'ArrowDown',code:'ArrowDown',keyCode:40,which:40,bubbles:true,cancelable:true})); });
          return 'key';
        }
        if(foreign(m)) return '';
        var s=getComputedStyle(m), part=m.clientHeight, zero=(m===document.scrollingElement?0:m.getBoundingClientRect().top+m.clientTop)+(parseFloat(s.scrollPaddingTop)||0), best=null;
        kids(m).forEach(function(k){
          var b=k.getBoundingClientRect(), c=getComputedStyle(k), d=b.top-zero-(parseFloat(c.scrollMarginTop)||0);
          if(/center/.test(c.scrollSnapAlign)) d=b.top+b.height/2-zero-part/2; else if(/end/.test(c.scrollSnapAlign)) d=b.bottom-zero-part;
          if(b.height>part*0.3&&d>part*0.2&&(best===null||d<best)) best=d;
        });
        if(best===null&&films(m)) return ''; // the last one
        var from=m.scrollTop, to=Math.min(room(m),from+(best===null?part:best));
        if(to-from<3) return '';
        glide(m,from,to); return 'scroll';
      }
      function glide(m,from,to){
        if(m.__glide) m.__glide.stop();
        var snap=m.style.scrollSnapType, soft=m.style.scrollBehavior, t0=now(), f=0, end=0;
        m.style.scrollSnapType='none'; m.style.scrollBehavior='auto';
        function done(){ cancelAnimationFrame(f); clearTimeout(end); m.style.scrollSnapType=snap; m.style.scrollBehavior=soft; if(m.__glide===us) m.__glide=null; if(mine===us) mine=null; }
        function go(){ var k=Math.min(1,(now()-t0)/400); m.scrollTop=from+(to-from)*(1-Math.pow(1-k,3)); if(k<1) f=requestAnimationFrame(go); else done(); }
        var us={give:done,stop:done}; m.__glide=mine=us;
        f=requestAnimationFrame(go);
        end=setTimeout(function(){ m.scrollTop=to; done(); },550);
      }

      var HANDS=['touchstart','touchmove','touchend','pointerdown','wheel'];
      function start(){
        stop(); mode=look(); if(!mode) return '';
        me.on=true; last=now(); quiet=0; ended=0; tries=0; asked=0; seen=null;
        HANDS.forEach(function(w){ addEventListener(w,touched,{capture:true,passive:true}); });
        again(mode==='films'?250:0);
        return mode;
      }
      function stop(){
        me.on=false; cancelAnimationFrame(frame); clearTimeout(timer);
        HANDS.forEach(function(w){ removeEventListener(w,touched,true); });
        if(mine) mine.give(); pos=null; seen=null; n=null;
      }
      return me;
    })()))
    """

    /// Where the like button nearest to the middle is, as JSON.
    static let like = """
    (function(){
      var yes=/^(like|нравится|лайк|gefällt mir|mag ich|подобається|поставить .{0,3}нравится)|как понравившееся|like this video|gefällt mir/, no=/dislike|unlike|не нравится|не понравил|mag ich nicht|gefällt mir nicht|уже|убрать|отменить/;
      var best=null, least=1e9;
      document.querySelectorAll('[data-e2e=like-icon],[data-e2e=browse-like-icon],button[aria-label],[role=button][aria-label],svg[aria-label]').forEach(function(n){
        var name=(n.getAttribute('aria-label')||'').toLowerCase();
        if(!n.matches('[data-e2e]')&&(!yes.test(name)||no.test(name))) return;
        var b=(n.closest('button,[role=button]')||n).getBoundingClientRect(), x=b.left+b.width/2, y=b.top+b.height/2;
        if(b.width<4||x<0||y<0||x>innerWidth||y>innerHeight) return;
        var d=Math.hypot(x-innerWidth/2,y-innerHeight/2);
        if(d<least){ least=d; best={x:x/innerWidth,y:y/innerHeight,what:'лайк'}; }
      });
      return best?JSON.stringify(best):null;
    })()
    """
    // END pull and tidy
}
