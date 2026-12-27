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
}