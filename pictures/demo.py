"""A pretend Mac behind the real dashboard pages, for make.sh. Every name and number in it is made up."""
import http.server,json,re,os,sys
D=os.path.dirname(os.path.abspath(__file__)); R=os.environ["STATIC"]+"/"
H="my-mac.example.ts.net"; LOOK="dark" if os.environ.get("DARK") else "light"
UNFOLD=";setInterval(()=>{const d=document.querySelector('details[data-steps]');if(d&&!d.open)d.open=true},100);"  # shows the steps of the first workflow
# The live connection of a pretend Mac: it only answers "still there?"
LINE="window.WebSocket=class{constructor(){this.readyState=0;setTimeout(()=>{this.readyState=1;this.onopen&&this.onopen()},50)}send(m){const t=JSON.parse(m).t;if(t!==undefined)setTimeout(()=>this.onmessage({data:JSON.stringify({t})}),20)}close(){this.readyState=3}}"
on=dict(installed=True,running=True,loaded=True,configured=True,pid=1)
ag=[dict(id="telegram",name="Telegram agent",about="",kind="bot",**on),dict(id="panel",name="This dashboard",about="",kind="self",**on),dict(id="keepawake",name="Keep awake",about="",kind="keepawake",**on)]
srv=[dict(port=3000,scheme="http",program="node",folder="/Users/sam/code/trip-planner",title="Trip planner",blocked="",shared=True,url=f"https://{H}:3000/",no_page=False),dict(port=5173,scheme="http",program="node",folder="/Users/sam/code/design-kit",title="Design kit",blocked="",shared=True,url=f"https://{H}:5173/",no_page=False),dict(port=8000,scheme="http",program="python3",folder="/Users/sam/code/trip-api",title="Trip API docs",blocked="",shared=False,url="",no_page=False)]
term=open(D+"/term.txt").read()
A={"/api/agents":ag,"/api/power":dict(never_sleeps=True,sleep_minutes=0,keepawake=dict(running=True,loaded=True),keepdisplay=dict(running=False,loaded=False),settings={},ac={},assertions={},holders=[],autorestart=True,sudo_ok=False,command="",sudoers_line=""),
"/api/servers":dict(servers=srv,stale=[],tailscale=True,fix=""),
"/api/tools":dict(installed=True,on=True,workflows=[dict(id="1",name="Morning report",count=3,ran=1797900000,made=1797000000,steps=[dict(text=a,where=b,pic=a!="Open Safari" and "cmd" not in a,after=False) for a,b in (("Open Safari",""),("Click “Today”","localhost:3000/trips"),("Press cmd+p","localhost:3000/trips/today"))]),dict(id="2",name="Tidy Downloads",count=6,ran=None,made=1797100000,steps=[dict(text="Open Finder",where="",pic=False,after=False)])],tips=[dict(id="1",app="Notes",text="Delete All is in the 3-dot menu above the list")]),
"/api/system":dict(hostname="my-mac.local",macos="27.3",chip="Apple M4",uptime=86400*23,load=[1.2,1,1],cpus=10,memory=dict(total=17179869184,used=9.1e9),disk=dict(total=494e9,used=212e9),tailscale=dict(installed=True,running=True,state="Running",tailnet="",dns=H,ips=[],peers=1),tools=dict(tmux=True,cliclick=True,brew=True),tmux=["main"],screen_sharing=False),
"/api/perms":dict(app=True,perms=dict(screen=True,accessibility=True,disk=True,apps=[],folders=[]),via_app=True),
"/api/term":dict(exists=True,text=term,cmd="node",cwd="/Users/sam/code/trip-planner",start_dir="/Users/sam",cols=48,rows=34,attached=0),"/api/health":{},
"/api/lan":dict(on=False,works=False,home=False,here=False,problem="",link=None,link2=None,fingerprint=""),"/api/phone-link":dict(ready=False,link=None,lan=False)}
def safe(b): return re.sub(r"env\(safe-area-inset-top[^)]*\)",os.environ.get("TOP","0px"),re.sub(r"env\(safe-area-inset-bottom[^)]*\)",os.environ.get("BOT","0px"),b))
class S(http.server.BaseHTTPRequestHandler):
    def log_message(s,*a):pass
    def do_GET(s):
        p,_,q=s.path.partition("?"); t="text/html"
        if p=="/frame": # "control" is the Screen tab with its switch turned on
            on=q=="control"; b=f'<body style="margin:0;background:#000"><iframe {"onload=contentDocument.getElementById(`ctrlToggle`).click()" if on else ""} src="/?tab={"screen" if on else q}" style="border:0;width:402px;height:874px;display:block"></iframe>'.encode()
        elif p=="/":
            b=open(R+"index.html").read().replace("<head>",f"<head><script>localStorage.setItem('mc-tab-v3','{q[4:]}');localStorage.theme='{LOOK}';{LINE}{UNFOLD if q[4:]=='tools' else ''}</script>",1); b=safe(b).encode()
        elif p=="/login": b=safe(open(R+"login.html").read()).encode()
        elif p=="/api/screenshot": b=open(D+"/desktop-800.jpg","rb").read() if "800" in q else open(D+"/desktop-1280.jpg","rb").read(); t="image/jpeg"
        elif p.startswith("/api/tools/"): b=open(D+"/step.jpg","rb").read(); t="image/jpeg"
        elif p in A: b=json.dumps(A[p]).encode(); t="application/json"
        else:
            f=R+p.replace("/static/","",1)
            if not os.path.isfile(f): s.send_error(404); return
            b=open(f,"rb").read(); t="text/css" if f.endswith("css") else "text/javascript" if f.endswith("js") else "image/png" if f.endswith("png") else "application/json"
            if t=="text/css": b=safe(b.decode()).encode()
        s.send_response(200); s.send_header("Content-Type",t); s.end_headers(); s.wfile.write(b)
http.server.ThreadingHTTPServer(("127.0.0.1",int(os.environ["P"])),S).serve_forever()
