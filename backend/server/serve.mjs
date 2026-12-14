import https from "node:https";
import {fileURLToPath,pathToFileURL} from "node:url";
import {readFile,realpath,writeFile} from "node:fs/promises";
import {existsSync} from "node:fs";
import path from "node:path";
import {certificates,runtime} from "./runtime.mjs";
export const publicFiles=new Map([
  ["/",["index.html","text/html; charset=utf-8"]],["/index.html",["index.html","text/html; charset=utf-8"]],
  ["/workspace.js",["workspace.js","text/javascript; charset=utf-8"]],["/operations.js",["operations.js","text/javascript; charset=utf-8"]],
  ["/workspace.css",["workspace.css","text/css; charset=utf-8"]],["/favicon.svg",["favicon.svg","image/svg+xml"]],["/product.svg",["product.svg","image/svg+xml"]]
]);
export function createApp(tls,handler){
  const packaged=new URL("../public/index.html",import.meta.url);
  const root=fileURLToPath(new URL(existsSync(packaged)?"../public/":"../web/",import.meta.url));
  return https.createServer(tls,async(req,res)=>{
    res.setHeader("X-Content-Type-Options","nosniff");res.setHeader("Referrer-Policy","no-referrer");
    res.setHeader("Content-Security-Policy","default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'");
    res.setHeader("Cache-Control","no-store");
    if(req.url.startsWith("/api/")) {await handler(req,res);return;}
    const file=publicFiles.get(req.url.split("?")[0]);
    if(!file || !["GET","HEAD"].includes(req.method)){res.writeHead(404);res.end();return;}
    try{
      const expected=path.resolve(root,file[0]);if(await realpath(expected)!==expected) throw Error();
      const bytes=await readFile(expected);res.setHeader("Content-Type",file[1]);res.end(req.method==="HEAD"?undefined:bytes);
    }catch{res.writeHead(404);res.end();}
  });
}
if(process.argv[1] && import.meta.url===pathToFileURL(path.resolve(process.argv[1])).href){
  const {handler,pool,store}=runtime();const server=createApp(certificates(),handler);
  server.listen(Number(new URL(process.env.NPOS_ORIGIN).port||443),"127.0.0.1",()=>console.log("BFF HTTPS lokal siap."));
  const sweep=setInterval(()=>store.sweep().catch(()=>{}),60000);sweep.unref();
  if(process.env.NPOS_DISPOSABLE && process.env.NPOS_AUDIT_PID_FILE)await writeFile(process.env.NPOS_AUDIT_PID_FILE,String(process.pid),{mode:0o600});
  for(const signal of ["SIGINT","SIGTERM"]) process.once(signal,()=>{clearInterval(sweep);server.close(()=>pool.end());});
}
