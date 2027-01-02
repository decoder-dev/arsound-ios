const {test} = require("node:test");
const assert = require("node:assert/strict");
const {extractCrossoundPlaylist} = require("../CrossoundShare/Resources/PlaylistReader.js");

// Minimal deterministic DOM contract fixture. Only DOM data consumed by the
// extractor is modeled; no live Yandex markup or protected recordings are used.
class El {
  constructor(tag, text="", href="", children=[], hidden=false) {
    Object.assign(this,{tag,innerText:text,href,children,hidden,nodeType:1,parentElement:null});
    for(const child of children) child.parentElement=this;
  }
  getAttribute(k){ return k==="href"?this.href:null; }
  getClientRects(){return this.hidden?[]:[{}];}
  closest(){return this.hidden||["nav","footer","aside"].includes(this.tag)?this:this.parentElement?.closest()||null;}
  querySelectorAll(query) {
    const matches = el => query==="a[href]"?el.tag==="a"&&!!el.href:
      query==="main,[role='main']"?el.tag==="main":
      query==="h1,[role='heading'][aria-level='1']"?el.tag==="h1":false;
    const result=[];
    function walk(node){ for(const c of node.children){if(matches(c))result.push(c);walk(c);} }
    walk(this);return result;
  }
  querySelector(query){return this.querySelectorAll(query)[0]||null;}
}
const a=(name,href,hidden=false)=>new El("a",name,href,[],hidden);
const row=(title,id,artists)=>new El("div","", "",[new El("div","","",[a(title,"/album/1/track/"+id)]),new El("div","","",artists.map(([n,i])=>a(n,"/artist/"+i)))]);
const location={origin:"https://music.yandex.ru",pathname:"/playlists/lk.11111111-1111-4111-8111-111111111111"};
const win={getComputedStyle(el){return {display:el.hidden?"none":"block",visibility:"visible",opacity:"1"};}};
const page=(rows)=>new El("body","","",[new El("main","","",[new El("h1","Мне нравится"),...rows]),new El("footer","","",[row("Player track",88,[["Player artist",9]])])]);

test("read rendered paired title and artists, not player or hidden rows",()=>{
  const hidden=row("Hidden",3,[["Hidden artist",6]]);hidden.hidden=true;
  const result=extractCrossoundPlaylist(page([row("Track — remix",1,[["Artist A",1],["Artist B",2]]),hidden,row("Другой",2,[["Артист",3]])]),location,win);
  assert.deepEqual(result,{url:location.origin+location.pathname,title:"Мне нравится",tracks:[{artist:"Artist A, Artist B", title:"Track — remix"},{artist:"Артист",title:"Другой"}]});
});
test("reject unrelated host and non-playlist routes",()=>{
  const doc=page([row("Song",1,[["Artist",1]])]);
  assert.equal(extractCrossoundPlaylist(doc,{...location,origin:"https://evil.example"},win),null);
  assert.equal(extractCrossoundPlaylist(doc,{...location,pathname:"/artist/1"},win),null);
});
test("reject unpaired or external artist links instead of guessing nearby row",()=>{
  const missing=new El("div","","",[a("Unpaired","/album/1/track/1"),a("Untrusted","https://evil.example/artist/1")]);
  const result=extractCrossoundPlaylist(page([missing,row("Valid",2,[["Artist",2]])]),location,win);
  assert.deepEqual(result.tracks,[{artist:"Artist",title:"Valid"}]);
});
test("deduplicate exact ordered metadata, preserve different versions",()=>{
  const result=extractCrossoundPlaylist(page([row("Track",1,[["Artist",1]]),row("Track",1,[["Artist",1]]),row("Track (Live)",2,[["Artist",1]])]),location,win);
  assert.deepEqual(result.tracks,[{artist:"Artist",title:"Track"},{artist:"Artist",title:"Track (Live)"}]);
});
test("fail closed on absent main and title",()=>{
  assert.equal(extractCrossoundPlaylist(new El("body","","",[row("Song",1,[["Artist",1]])]),location,win),null);
});
