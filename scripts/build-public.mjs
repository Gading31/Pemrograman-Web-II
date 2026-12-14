// Explicit static output allowlist. Backend source never enters the public document root.
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {copyFile,lstat,mkdir,realpath,readFile,readdir,rm,stat} from 'node:fs/promises';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
const root=path.resolve(fileURLToPath(new URL('..',import.meta.url)));
const files=[
  "assets/css/admin.css",
  "assets/css/auth.css",
  "assets/css/base.css",
  "assets/css/components.css",
  "assets/css/distribution.css",
  "assets/css/inventory.css",
  "assets/css/landing.css",
  "assets/css/layout.css",
  "assets/css/m6.css",
  "assets/css/pages.css",
  "assets/css/pos.css",
  "assets/css/pricing.css",
  "assets/css/products.css",
  "assets/css/reporting.css",
  "assets/css/tokens.css",
  "assets/favicon.svg",
  "assets/images/products/category-baby.svg",
  "assets/images/products/category-cleaning.svg",
  "assets/images/products/category-household.svg",
  "assets/images/products/category-personal-care.svg",
  "assets/images/products/category-seasoning.svg",
  "assets/images/products/category-tobacco.svg",
  "assets/images/products/placeholder.svg",
  "assets/images/products/prd-001.svg",
  "assets/images/products/prd-002.svg",
  "assets/images/products/prd-003.svg",
  "assets/images/products/prd-004.svg",
  "assets/images/products/prd-005.svg",
  "assets/images/products/prd-006.svg",
  "assets/js/auth/role-access.js",
  "assets/js/components.js",
  "assets/js/data/branch-expansion.js",
  "assets/js/data/catalog-expansion.js",
  "assets/js/data/demo-accounts.js",
  "assets/js/data/demo-seed.js",
  "assets/js/data/inventory-seed.js",
  "assets/js/data/presentation-seed.js",
  "assets/js/main.js",
  "assets/js/navigation.js",
  "assets/js/page-template-loader.js",
  "assets/js/pages/distribution-page.js",
  "assets/js/pages/inventory-page.js",
  "assets/js/pages/login-page.js",
  "assets/js/pages/pos-page.js",
  "assets/js/pages/pricing-page.js",
  "assets/js/pages/products-page.js",
  "assets/js/pages/reporting-page.js",
  "assets/js/pages/settings-page.js",
  "assets/js/pages/shift-reconciliation-page.js",
  "assets/js/pages/transaction-history-page.js",
  "assets/js/pages/users-page.js",
  "assets/js/repositories/administration-repository.js",
  "assets/js/repositories/distribution-repository.js",
  "assets/js/repositories/inventory-repository.js",
  "assets/js/repositories/local-storage-repository.js",
  "assets/js/repositories/product-image-repository.js",
  "assets/js/repositories/session-repository.js",
  "assets/js/services/administration-service.js",
  "assets/js/services/auth-service.js",
  "assets/js/services/demo-stock-provisioning-service.js",
  "assets/js/services/distribution-service.js",
  "assets/js/services/inventory-service.js",
  "assets/js/services/pos-service.js",
  "assets/js/services/presentation-transaction-provisioning-service.js",
  "assets/js/services/pricing-service.js",
  "assets/js/services/product-image-service.js",
  "assets/js/services/product-service.js",
  "assets/js/services/reporting-service.js",
  "assets/js/services/transaction-service.js",
  "assets/js/theme.js",
  "index.html",
  "layout.html",
  "pages/access-denied.html",
  "pages/distribution.html",
  "pages/inventory.html",
  "pages/login.html",
  "pages/overview.html",
  "pages/pos.html",
  "pages/pricing.html",
  "pages/products.html",
  "pages/reports.html",
  "pages/settings.html",
  "pages/shifts.html",
  "pages/transactions.html",
  "pages/users.html"
];
const output=path.join(root,'public-site');
assert.equal(await realpath(root),root);
assert.equal(path.resolve(output),path.resolve(root,'public-site'));
async function validateExistingOutput(directory){
 const metadata=await lstat(directory);
 assert.ok(metadata.isDirectory()&&!metadata.isSymbolicLink(),'Output must be a real directory.');
 assert.equal(await realpath(directory),directory,'Output junction rejected.');
 for(const item of await readdir(directory)){
  const child=path.join(directory,item),childMetadata=await lstat(child);
  assert.ok(!childMetadata.isSymbolicLink(),'Output symlink rejected: '+item);
  assert.equal(await realpath(child),child,'Output junction rejected: '+item);
  assert.ok(childMetadata.isFile()||childMetadata.isDirectory(),'Unsafe output entry: '+item);
  if(childMetadata.isDirectory())await validateExistingOutput(child);
 }
}
try{
 await lstat(output);
 await validateExistingOutput(output);
 await rm(output,{recursive:true,force:false});
}catch(error){if(error.code!=='ENOENT')throw error;}
await mkdir(output,{recursive:false});
const entries=[];
for(const rel of files){
 const from=path.resolve(root,rel),actual=await realpath(from);
 assert.equal(actual,from,'Source symlink rejected: '+rel);assert.ok((await stat(from)).isFile());
 const to=path.resolve(output,rel);assert.ok(to.startsWith(output+path.sep));
 await mkdir(path.dirname(to),{recursive:true});await copyFile(from,to);
 const bytes=await readFile(to);entries.push({path:rel,bytes:bytes.length,sha256:createHash('sha256').update(bytes).digest('hex')});
}
const tree=createHash('sha256').update(entries.map(x=>x.path+'\0'+x.bytes+'\0'+x.sha256+'\n').join('')).digest('hex');
console.log(JSON.stringify({output,files:entries.length,bytes:entries.reduce((a,x)=>a+x.bytes,0),sha256:tree}));
