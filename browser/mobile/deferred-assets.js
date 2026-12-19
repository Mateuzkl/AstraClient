(function(root,factory){
  const api=factory();
  if(typeof module==='object'&&module.exports)module.exports=api;
  else root.AstraDeferredAssets=api;
})(globalThis,()=>{
  'use strict';
  const digest=async bytes=>Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)),v=>v.toString(16).padStart(2,'0')).join('');
  function validate(manifest){
    if(!manifest||manifest.schema!==1||!Array.isArray(manifest.files)||manifest.files.length>10000)throw Error('Invalid optional-artwork manifest');
    const seen=new Set();
    for(const f of manifest.files){
      if(!f||!/^\/(data|modules|mods)\/[\w./-]+\.png$/.test(f.path)||f.path.includes('..')||seen.has(f.path)||
        !/^assets\/[a-f0-9]{64}\.png$/.test(f.file)||!/^([a-f0-9]{64})$/.test(f.sha256)||f.file!==`assets/${f.sha256}.png`||
        !Number.isSafeInteger(f.size)||f.size<=0||f.size>32*1024*1024||
        !Number.isInteger(f.width)||f.width<=0||f.width>8192||!Number.isInteger(f.height)||f.height<=0||f.height>8192||f.width*f.height>16777216)
        throw Error('Invalid optional-artwork entry');
      seen.add(f.path);
    }
    return manifest;
  }
  function createLoader({manifest,baseUrl,fetcher=globalThis.fetch,cache=null,hash=digest,deliver=()=>{},writeFile=()=>{},concurrency=2}){
    const entries=new Map(validate(manifest).files.map(f=>[f.path,f]));
    const queue=[],pending=new Set();let active=0;
    const stats={requests:0,networkBytes:0,cacheHits:0,errors:0};
    async function load(entry){
      const url=new URL(entry.file,baseUrl).href;
      let bytes;
      if(cache){
        try{const response=await cache.match(url);if(response){const candidate=await response.arrayBuffer();
          if(candidate.byteLength===entry.size&&await hash(candidate)===entry.sha256){bytes=new Uint8Array(candidate);stats.cacheHits++;}
          else await cache.delete(url);
        }}catch(_){}
      }
      if(!bytes){
        const controller=new AbortController();
        let timer;
        const arm=()=>{clearTimeout(timer);timer=setTimeout(()=>controller.abort(),30000);};
        arm();
        try{
          const response=await fetcher(url,{credentials:'same-origin',cache:'force-cache',signal:controller.signal});
          if(!response.ok)throw Error('Artwork download failed');
          let buffer;
          if(response.body&&response.body.getReader){
            const reader=response.body.getReader(),output=new Uint8Array(entry.size);
            let received=0;
            for(;;){
              const {done,value}=await reader.read();
              if(done)break;
              arm();
              if(received+value.byteLength>entry.size){await reader.cancel();throw Error('Artwork exceeds expected size');}
              output.set(value,received);received+=value.byteLength;
            }
            if(received!==entry.size)throw Error('Incomplete artwork download');
            buffer=output.buffer;
          }else buffer=await response.arrayBuffer();
          if(buffer.byteLength!==entry.size||await hash(buffer)!==entry.sha256)throw Error('Artwork integrity check failed');
          bytes=new Uint8Array(buffer);stats.networkBytes+=buffer.byteLength;
          if(cache)cache.put(url,new Response(buffer,{headers:{'Content-Type':'image/png'}})).catch(()=>{});
        }finally{clearTimeout(timer);}
      }
      writeFile(entry.path,bytes);
      deliver(entry.path,bytes,true);
    }
    function pump(){
      while(active<concurrency&&queue.length){
        const entry=queue.shift();active++;
        load(entry).catch(()=>{stats.errors++;deliver(entry.path,null,false);}).finally(()=>{active--;pending.delete(entry.path);pump();});
      }
    }
    return {stats,request(path){
      const entry=entries.get(path);
      if(!entry){deliver(path,null,false);return false;}
      if(pending.has(path))return false;
      pending.add(path);queue.push(entry);stats.requests++;pump();return true;
    }};
  }
  return {validate,createLoader};
});
