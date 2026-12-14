import {createHash} from "node:crypto";
import {copyFile,readFile,writeFile,realpath,lstat,mkdir,mkdtemp,readdir} from "node:fs/promises";
import path from "node:path";
import {fileURLToPath} from "node:url";
import {publicFiles} from "../server/serve.mjs";
const root=fileURLToPath(new URL("../",import.meta.url));
const evidence=path.resolve(root,"../artifacts/backend-audit");await mkdir(evidence,{recursive:true});
const dir=await mkdtemp(path.join(evidence,"backend-release-"));
const files=[];
async function put(rel,bytes){
 const output=path.join(dir,rel);await mkdir(path.dirname(output),{recursive:true});await writeFile(output,bytes,{flag:"wx"});
 files.push({path:rel,bytes:bytes.length,sha256:createHash("sha256").update(bytes).digest("hex")});
}
async function copy(from,to){const f=path.resolve(root,from);if(!(await lstat(f)).isFile()||await realpath(f)!==f)throw Error("Invalid source");await put(to,await readFile(f));}
for(const [file] of new Map([...publicFiles.values()].map(([file])=>[file,true])))await copy("web/"+file,"public/"+file);
for(const module of ["handler","runtime","security","session-store","upstream","serverless","serve"])await copy("server/"+module+".mjs","server/"+module+".mjs");
await copy("package.json","package.json");await copy("package-lock.json","package-lock.json");
await put("api/entry.mjs",Buffer.from(`import entry from "../server/serverless.mjs";
export default async function handle(request,response) {
 const url=new URL(request.url,"https://backend.invalid");
 const route=url.searchParams.get("npos_route");
 if(route) {
  if(!/^(?:auth\\/(?:login|session|assignments|context|activity|refresh|logout)|foundation\\/scope|read\\/[A-Za-z]+|write\\/[A-Za-z]+|write-status\\/[0-9a-fA-F-]{36})$/.test(route)) {
   response.writeHead(404);response.end();return;
  }
  url.searchParams.delete("npos_route");
  request.url="/api/"+route+url.search;
 }
 return entry(request,response);
}
`));
await put("vercel.json",Buffer.from(JSON.stringify({framework:null,buildCommand:"",outputDirectory:"public",rewrites:[{source:"/api/:path*",destination:"/api/entry?npos_route=:path*"}]},null,2)+"\n"));
files.sort((a,b)=>a.path<b.path?-1:a.path>b.path?1:0);
const digest=createHash("sha256").update(files.map(x=>x.path+"\t"+x.bytes+"\t"+x.sha256+"\n").join("")).digest("hex");
const manifest={format:1,files,bytes:files.reduce((s,x)=>s+x.bytes,0),sha256:digest};
await writeFile(dir+".manifest.json",JSON.stringify(manifest,null,2)+"\n",{flag:"wx"});
console.log(JSON.stringify({directory:dir,files:files.length,bytes:manifest.bytes,sha256:digest}));
