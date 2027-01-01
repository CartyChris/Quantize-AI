import json,subprocess,time,urllib.request as u
from concurrent.futures import ThreadPoolExecutor as P
Q=["What is 48 × 27? Show the steps briefly, then give the final number.","Write a Python function is_palindrome(s) that ignores case and non-alphanumeric characters. Output only the code.","List exactly three primary colors as a JSON array of lowercase strings. Output only the JSON.","In two sentences, explain why the sky appears blue."]
def ask(q):
    r=u.Request("http://127.0.0.1:8099/v1/chat/completions",json.dumps(dict(messages=[dict(role="user",content=q)],temperature=0,max_tokens=700,seed=7)).encode(),{"Content-Type":"application/json"})
    o=json.load(u.urlopen(r,timeout=600)); return o["choices"][0]["message"]["content"],o["usage"]["completion_tokens"]
for name,extra in [("processor",["-dev","none"]),("gpu",[])]:
    s=subprocess.Popen(["/tmp/l/llama-server","-m","/tmp/q.gguf","--port","8099","-c","4096","-ngl","999",*extra],stdout=open("/tmp/s.log","w"),stderr=subprocess.STDOUT)
    for _ in range(200):
        try: u.urlopen("http://127.0.0.1:8099/health",timeout=2); break
        except Exception: time.sleep(.3)
    try:
        ask("hi"); ref=None
        for rep in range(3):
            for w in (1,3):
                t=time.time()
                with P(w) as p: a=list(p.map(ask,Q))
                d=time.time()-t; n=sum(x[1] for x in a); ref=ref or a
                print(f"@@SAY {name} width={w} {d:.2f}s tokens={n} {n/d:.1f} tok/s same={sum(x[0]==y[0] for x,y in zip(a,ref))}/4",flush=True)
    except Exception as e: print("@@SAY",name,"failed",e)
    s.kill(); s.wait()
