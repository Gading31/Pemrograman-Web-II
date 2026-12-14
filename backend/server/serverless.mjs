// Only packaged under api/. Server modules remain outside the static output.
import {runtime} from "./runtime.mjs";
let handler;
export default async function entry(req,res) {
  try{
    handler??=runtime().handler;
    return await handler(req,res);
  }catch{
    res.writeHead(503,{"Cache-Control":"no-store","Content-Type":"application/json"});
    res.end(JSON.stringify({code:"BACKEND_NOT_CONFIGURED"}));
  }
}
