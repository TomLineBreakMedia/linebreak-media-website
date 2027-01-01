import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { withSupabase } from "jsr:@supabase/server@^1";
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"GET, POST, OPTIONS"};
function json(data:unknown,status=200){return new Response(JSON.stringify(data),{status,headers:{...cors,"Content-Type":"application/json"}});}
function clean(v:unknown,max=2000){return typeof v==="string"?v.trim().slice(0,max):"";}
function esc(v:unknown){return String(v??"").replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;").replace(/"/g,"&quot;").replace(/'/g,"&#39;");}
async function hashToken(token:string){const d=await crypto.subtle.digest("SHA-256",new TextEncoder().encode(token));return Array.from(new Uint8Array(d)).map(x=>x.toString(16).padStart(2,"0")).join("");}
async function emailApplicant(app:any,action:string,notes:string){
 const key=Deno.env.get("RESEND_API_KEY");if(!key)throw new Error("RESEND_API_KEY is not configured");
 const from=Deno.env.get("RESEND_FROM_EMAIL")||"BREAKMATCH Sports Media <applications@send.breakmatch.media>";
 const safeNotes=esc(notes).replace(/\n/g,"<br>");
 let subject="",heading="",body="";
 if(action==="approve"){
  subject="Your organisation has been verified by BREAKMATCH";heading="Your organisation application has been approved";
  body="<p>Hello "+esc(app.contact_name)+",</p><p>We're pleased to confirm that <strong>"+esc(app.organisation_name)+"</strong> has been approved and verified on BREAKMATCH.</p><p>Your BREAKMATCH account has been linked as the organisation owner. You can now sign in and access your organisation bookings.</p><p><a href='"+esc((Deno.env.get("BREAKMATCH_SITE_URL")||"").replace(/\/$/,""))+"/dashboard.html' style='display:inline-block;background:#071a33;color:white;padding:12px 18px;text-decoration:none;border-radius:5px'>Open your BREAKMATCH account</a></p>";
 }else if(action==="reject"){
  subject="Update on your BREAKMATCH organisation application";heading="An update on your organisation application";
  body="<p>Hello "+esc(app.contact_name)+",</p><p>Thank you for applying to register <strong>"+esc(app.organisation_name)+"</strong> with BREAKMATCH.</p><p>After reviewing the application, we're unable to approve it at this time.</p>"+(notes?"<p><strong>Additional information:</strong><br>"+safeNotes+"</p>":"");
 }else{
  subject="More information requested – BREAKMATCH organisation application";heading="We need a little more information";
  body="<p>Hello "+esc(app.contact_name)+",</p><p>Thank you for applying to register <strong>"+esc(app.organisation_name)+"</strong>. Before completing our review, please provide:</p><div style='background:#f2f5f8;padding:15px;border-left:4px solid #d4a94f'>"+safeNotes+"</div><p>Please reply to this email. Your application remains under review.</p>";
 }
 const html="<div style='font-family:Arial,sans-serif;max-width:620px;margin:auto;color:#17283d;line-height:1.6'><div style='background:#071a33;padding:22px;color:white;font-size:22px;font-weight:bold'>BREAK<span style='color:#d4a94f'>MATCH</span></div><div style='padding:25px'><h2 style='color:#071a33'>"+heading+"</h2>"+body+"<p><strong>BREAKMATCH Sports Media</strong><br>The Stories Behind The Sport</p></div></div>";
 const res=await fetch("https://api.resend.com/emails",{method:"POST",headers:{"Authorization":"Bearer "+key,"Content-Type":"application/json"},body:JSON.stringify({from,to:[app.contact_email],subject,html,text:heading+"\n\n"+notes+"\n\nBREAKMATCH Sports Media"})});
 if(!res.ok)throw new Error("Applicant email failed: "+await res.text());
}
export default {fetch:withSupabase({auth:"publishable"},async(req,ctx)=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
 try{
  const url=new URL(req.url),body=req.method==="POST"?await req.json():{};
  const token=clean(req.method==="GET"?url.searchParams.get("token"):body.token,200);
  if(!token||token.length<40)return json({error:"This review link is invalid."},400);
  const tokenHash=await hashToken(token);
  if(req.method==="GET"){
   const {data:t,error:te}=await ctx.supabaseAdmin.from("organisation_application_review_tokens").select("application_id,admin_user_id,expires_at,used_at").eq("token_hash",tokenHash).maybeSingle();
   if(te)throw te;
   if(!t||t.used_at||new Date(t.expires_at).getTime()<=Date.now())return json({error:"This review link is invalid, expired or already used."},410);
   const {data:admin,error:ae}=await ctx.supabaseAdmin.from("admin_users").select("user_id").eq("user_id",t.admin_user_id).maybeSingle();
   if(ae)throw ae;if(!admin)return json({error:"This administrator is no longer authorised."},403);
   const {data:app,error}=await ctx.supabaseAdmin.from("organisation_applications").select("id,status,organisation_name,organisation_type,website,country,contact_name,contact_email,contact_phone,description,created_at").eq("id",t.application_id).maybeSingle();
   if(error)throw error;if(!app)return json({error:"The application could not be found."},404);
   return json({application:app});
  }
  if(req.method==="POST"){
   const action=clean(body.action,30),notes=clean(body.notes,4000);
   if(!["approve","reject","request_info"].includes(action))return json({error:"Choose a valid review action."},400);
   if(action==="request_info"&&!notes)return json({error:"Please explain what additional information you need."},400);
   const {data:result,error}=await ctx.supabaseAdmin.rpc("review_organisation_application",{p_token_hash:tokenHash,p_action:action,p_admin_notes:notes||null});
   if(error)throw error;if(!result?.success)return json({error:"This application has already been reviewed."},409);
   let emailSent=false,warning=null;
   try{
    const {data:app,error:appError}=await ctx.supabaseAdmin.from("organisation_applications").select("organisation_name,contact_name,contact_email").eq("id",result.application_id).single();
    if(appError)throw appError;await emailApplicant(app,action,notes);emailSent=true;
   }catch(e){console.error("Application updated but applicant notification failed",e);warning="The application was updated, but the applicant notification email could not be sent.";}
   return json({success:true,action,organisation_id:result.organisation_id,email_sent:emailSent,warning});
  }
  return json({error:"Method not allowed."},405);
 }catch(error){console.error("Organisation review error",error);return json({error:error instanceof Error?error.message:"The review could not be completed."},500);}
})};
