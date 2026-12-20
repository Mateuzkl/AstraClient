/* Mobile package: optional artwork on first draw and paged, versioned sprites. */
(function(){
  'use strict';
  const base=new URL('.',location.href).href;
  const memory=()=>Module.wasmMemory ? new Uint8Array(Module.wasmMemory.buffer) : Module.HEAPU8;
  function deliverImage(path,bytes,ok){
    if(!Module._astra_deferred_image_loaded)return;
    if(!ok||!bytes){Module.ccall('astra_deferred_image_loaded',null,['string','number','number','number'],[path,0,0,0]);return;}
    const pointer=Module._malloc(bytes.byteLength);
    if(!pointer){Module.ccall('astra_deferred_image_loaded',null,['string','number','number','number'],[path,0,0,0]);return;}
    try{
      memory().set(bytes,pointer);
      Module.ccall('astra_deferred_image_loaded',null,['string','number','number','number'],[path,pointer,bytes.byteLength,1]);
    }finally{Module._free(pointer);}
  }
  async function cache(name){try{return await caches.open(name);}catch(_){return null;}}
  async function json(file){
    const response=await fetch(new URL(file,base),{cache:'no-store',credentials:'same-origin'});
    if(!response.ok)throw Error('Não foi possível carregar '+file);
    return response.json();
  }
  // Only the entries of this deployment; others on the same origin keep theirs.
  Module.astraClearProgressiveCache=async()=>{
    for(const name of ['astra-sprite-pages-v1','astra-artwork-v1']){
      const store=await cache(name);
      if(!store)continue;
      for(const request of await store.keys())
        if(request.url.startsWith(base+'cached-sprite-page/')||request.url.startsWith(base+'assets/'))await store.delete(request);
    }
  };
  const ready=Promise.all([json('spr-manifest.json'),json('deferred-manifest.json'),cache('astra-sprite-pages-v1'),cache('astra-artwork-v1')])
    .then(([spr,art,pageCache,artCache])=>{
      AstraSprPager.validateSprManifest(spr);
      Module.astraSpriteUuid=spr.uuid;
      // Hash-addressed pages survive sprite revisions when their bytes did not change.
      const key=i=>new URL('cached-sprite-page/'+spr.hashes[i],base).href;
      const pageStore=pageCache?{
        getMeta:async()=>({uuid:spr.uuid,pageSize:spr.pageSize,size:spr.size}),
        putMeta:async()=>{},clearPages:async()=>{},
        getPage:async i=>{const hit=await pageCache.match(key(i));return hit?hit.arrayBuffer():null;},
        putPage:async(i,bytes)=>pageCache.put(key(i),new Response(bytes)),close(){}
      }:null;
      const pager=AstraSprPager.createPager({manifest:spr,baseUrl:base,store:pageStore,maxConcurrent:4,
        onDeliver(index,bytes,ok){
          if(!Module._astra_spr_page_loaded)return;
          if(!ok||!bytes){Module._astra_spr_page_loaded(index,0,0,0);return;}
          const pointer=Module._malloc(bytes.byteLength);
          if(!pointer){Module._astra_spr_page_loaded(index,0,0,0);return;}
          try{memory().set(bytes,pointer);Module._astra_spr_page_loaded(index,pointer,bytes.byteLength,1);}
          finally{Module._free(pointer);}
        }});
      Module.astraRequestSprPage=index=>pager.requestPage(index);
      // Pages of what the server just sent, fetched before it is drawn (see Map::prefetchSprites).
      Module.astraPrefetchSprPage=index=>pager.prefetchPage(index);
      Module.astraSpriteStats=()=>pager.getStats();
      const artwork=AstraDeferredAssets.createLoader({manifest:art,baseUrl:base,cache:artCache,
        deliver:deliverImage,writeFile:(path,bytes)=>FS.writeFile(path,bytes)});
      Module.astraDeferredRequest=path=>artwork.request(path);
      Module.astraDeferredStats=artwork.stats;
      return true;
    });
  Module.astraPrepareSpritesPromise=ready;
  Module.preRun.push(()=>{
    addRunDependency('astra-progressive-manifests');
    ready.then(()=>removeRunDependency('astra-progressive-manifests'),error=>{
      console.error('Astra Web: '+error.message);
      if(window.AstraLauncher)AstraLauncher.failed('Não foi possível carregar os catálogos do jogo. Recarregue para tentar novamente.');
    });
  });
})();
