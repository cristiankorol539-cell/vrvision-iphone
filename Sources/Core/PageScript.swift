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
        if(own) tap(n,X,Y,f); else tap(e,x,y,f);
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
      function away(n){
        whole(n).style.setProperty('display','none','important');
        if(document.body.style.overflow==='hidden') document.body.style.overflow=''; // the page was locked under it
      }
      function look(){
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
    // END pull and tidy
}
