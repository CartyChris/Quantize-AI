# Desktop app (Windows and Linux)

`ui/` (web UI) ⇄ `main.js`/`preload.js` (Electron) or `dev-server.js` ⇄ `qai-server` (Swift, the Mac app's own stores) over stdio, one JSON object per line.

## Wire format
- UI → server: `{"id":1,"method":"chat.send","params":{...}}`  → `{"id":1,"result":…}` or `{"id":1,"error":"message"}`
- server → UI: `{"event":"state","data":{"app":{…},"chat":{…}}}` — each top-level key is a whole snapshot of one store; only changed stores are sent.
- Server asks the person something: `{"event":"confirm","data":{"id":"c1","title","message","action"}}` → UI calls `answer {id, value: true|false}`.

## Naming rule (no translation layer, so both sides can be written from the Swift)
- State keys: `app` is AppModel itself; `quantize`, `chat`, `compare`, `activity`, `lab`, `train`, `agent`, `nvidia`, `discover`, `toolServers`, … are AppModel's store properties.
- Inside a store, keys are the Swift property names (stored, plus computed ones the views read). Enums are their raw values (add `title`/`symbol` fields where views show them). URLs are path strings. Dates are ISO 8601.
- Method = `<store>.<swiftFunctionName>` (`app.` for AppModel); params use the Swift parameter names, e.g. `quantize.attach {"url":"/path"}`.
- Writing a property (a SwiftUI binding): `set {"path":"chat.temperature","value":0.7}`.
- `app.openURL {url}`, `app.reveal {path}` open a link or show a file.

## UI module contract
`ui/screens/<section>.js`, one per AppSection raw value, exports:
```js
export const title = 'Chat';
export const subtitle = (state) => '';          // optional
export const toolbar = (state, api, ui) => [];  // optional, nodes for the right of the toolbar
export const render = (state, api, ui) => node; // the screen body
```
- `state` is the merged snapshots; treat anything as possibly missing (`state.chat?.messages ?? []`).
- `api.call(method, params)`, `api.set(path, value)`, `api.pick({kind:'model'|'folder'|'file'|'save', title, filters})` → path or null.
- `ui.local` is this screen's view-only state (SwiftUI `@State`); mutate then `ui.render()`.
- Build with `h()` from `lib.js` and the components in `components.js`; icons by SF Symbol name in `icons.js` (add your own drawings for missing names; never copy Apple's).
- `ui/settings.js` exports `render(state, api, ui)` for the settings sheet; `ui/overlays.js` exports `render(state, api, ui)` returning an array of nodes (agent bar, activity box, pet, confetti).
- Never put model or server text into innerHTML.

## State reference (as implemented by `Sources/Server`)
Only changed top-level keys are sent. Nil values are omitted. Struct values use their Swift property names (snake-free); `id` is included where the Swift type is Identifiable.

**Events**: `state`, `confirm`, `openURL {url}`, `reveal {path}`. `ready {}` (call, no params) makes the server resend every key.

**set**: `set {path,value}` works on any settable property listed below, including nested ones (`app.profile.useDetected`, `app.roles.judge`, `train.config.iters`, `quantize.ladder.2.enabled`, `nvidia.config.runName`). Side effects the Mac views do with onChange are done by the server (ladder rebuild on budget/context/format, discover search on format, dataset refresh on selection).

**app**: section, sections[{id,title,symbol}], hardware{chip,cores,performanceCores,ramBytes,ramGB,summary}, providers[{kind,model,baseURL,command,id,title,subtitle,symbol,usesBaseURL,cliName,ok,detail,hasKey}], providerHealth{kind:bool}, activeProvider*, activeKind, activeKindTitle, activeKindSymbol, aiStatus{ok,text,detail}, roleList[{id,title}], roles*, teacherKinds*, outputRoot*, freeBytes, customPython*, llama{quantize,server,imatrix,perplexity,origin,canConvert}, mlx{python,version,origin,hasTorch}, enginesChecked, mlxInstalling, mlxLog[], mlxError, library[{id,name,url,format,formatTitle,quant,sizeBytes,origin,group,modified}], libraryLoading, extraPaths*, console[{id,time,text,kind}] (last 500), toast, profile*{useDetected,chip,ramGB,reservedGB,notes,effectiveChip,effectiveRAM,modelBudgetGB,promptText}, petEnabled*, petName*, petSize*, petHue*, petChatty*, hudEnabled*, celebrations*, agentMaxSteps*, shareBrainNotes*, notifyWhenDone*, aiTimeoutMinutes*, textScale*, confettiTick, theme*, themes[], appearance*, backdrop*, scene*, sceneKind, sceneOn, scenes[{id,title,blurb}], sceneStrength*, sceneBlur*, sceneSaturation*, sceneSpeed*, sceneThemed*, sceneParallax*, sceneReacts*, sceneCycle*, sceneQuality*, sceneFPS*, sceneYields*, scenePauses*, scenePulse, isWorking, agentTools[{name,summary}], codeCheckUnavailable (message when generated code cannot be sandboxed), hasHFToken, brainRoot, knowledgeRoot. (`*` = settable.)
Methods: flash{message}, log{text}, clearConsole, celebrate, nextScene{step?}, checkSignIns, refreshEngines, installMLX{torch?}, refreshLibrary, setConfig{kind,model?,baseURL?,command?}, setKey{account,value} (account = provider kind or "huggingface"; keys are never sent back), testProvider{kind}→{ok,text}, listModels{kind}→[string], signIn{kind}, addExtraPath{path}, removeExtraPath{path}, trashModel{id}, addToOllama{url,name}→tag, linkIntoLMStudio{url,name}, openURL{url}, reveal{path}, deleteRun{id}, deleteDataset{id}, removeTrace{traceID}, knowledgeFiles→[path], knowledgeAdd{urls}, knowledgeRemove{path}, knowledgeSearch{query}→[{source,text,score}], traces→[span tree], clearTraces, exportTraces{url}, saveConsole{url,ids?}.

**quantize**: source{name,url,format,formatTitle,architecture,paramCount,sizeBytes,layerCount,contextLength,precisionLabel,details,tensorMix,…no tensors}, isInspecting, loadError, targetFormat*, budgetGB*, budgetChoices, context*, goal*, ladder*[{label,enabled,…,estimate{…},fit,estimatedBytes}], planSummary, planRecommended, planProvider, isPlanning, planError, useImatrix*, aiCalibration*, measureQuality*, runProbes*, aiJudge*, stopOnCliff*, cliff*, calibrationFile*, threads*, probes*[{category,prompt,…}], isRunning, phase, prepTitle, prepFraction, rows{label:{state,fraction,note,metrics}}, reference, referenceLabel, aiFeed[], report, runError, startedAt, finishedAt, enabledCount, hasResults, recommendedLabel.
Methods: attach{url}, detach, rebuildLadder, resetRun, planWithAI, start, cancel, addProbe, removeProbe{index}, restoreProbes.

**chat**: model, status("idle"|"loading"|"ready"|"failed"), statusError, messages[{id,role,content,reasoning,tokens,tps,streaming,error,finish,attachments,check,automatic,html}], input*, attachments[{id,name,chars}], isGenerating, loadSeconds, history[{id,title,updated,modelName}], conversationID, previewHTML*, trainedContext, systemPrompt*, temperature*, topP*, topK*, minP*, repeatPenalty*, maxTokens*, contextSize*, kvCacheType*, contextShift*, extendContext*, thinking*("Model default"|"On"|"Off"), autoContinue*, maxContinues*, useKnowledge*, runCode*, bestOf*, draftPath*, cpuMoeLayers*, apiBase, memoryNeed.
Methods: load{id|path}, reload, unload, eject, clear, stop, send{text?}, regenerate{thinking?}, continueReply, open{id}, delete{id}, attach{urls}, removeAttachment{id}, loadHistory, savePreview{url}.

**compare**: selected[], prompt*, results[{id,model,state,text,tps,loadSeconds,error}], isRunning, verdict, isJudging. Methods: toggle{id}, run, stop, judge.

**activity**: jobs[{id,title,provider,startedAt,finishedAt,ok,running,progress,note,steps[{id,kind,title,detail}]}] (last 60 steps each), expanded*, dismissed*, focus*, currentID, isBusy.

**lab**: model{…,tensors[{name,shape,type,params,bytes,bits,layer}]}, error, stats{name:{…}}, statsLoading, metric*, metrics[], selected, grid, gridFor, gridLoading, importance[], scanning, leastImportant[4], ops[{id,op,pattern,amount,layers,key,value,summary}], outputName*, busy, progress, note, lastOutput, sparse, sparsifySupported, programGoal*, programRounds*, programLog[], program, question*, asking, askNote, answers*[], labAI*, aiTitle, searchMode*, searchQuery*, searchKind*("auto"|"tensors"|"numbers"|"tokens"|"concept"|"activations"), searchKinds[{id,title}], searchWithAI*, searchPrivacy, searching, searchNote, searchError, searchResult{query,notes[],sections[{kind,title,note,weak,total,hits[{id,kind,title,snippet,score,tensor,layer,index,axis,detail,weak}]}]}, searchAnswer{question,answer,by,searches[],cited[hit],warnings[]}.
Methods: open{url}, loadStats, select{name?}, scanLayers, addOp{op,pattern?,amount?,layers?,key?,value?}, removeOp{id}, clearOps, apply, ask{text?}, stopAsking, search, stopSearch, programWeights{goal?}, cancel, sparsify{experts,active,recover}, projectedActive{experts,active}→number, mergeSpecialists{parts:[{url,prompts[]}]}.

**train**: datasets[], selectedDataset*, dataset, traces[] (first 500), runs[], student, config*, coachRounds*, method*("code"|"finetune"|"coach"|"campaign"), gym*, gymRounds[], campaignRounds*, tracesPerRound*, hfDataset*, hfLimit*, newName*, newGoal*, trainCount*, evalCount*, busy, stage, progress, note, liveLoss[], liveVal[], before, after, peakGB, error, notes*, gymTaskCount, gymPlan, gymBank{exercises,solvedAlone,verified,own,exam,teacherExam[{id,tier,skill,entry,prompt}]} (the Practice card: `verified` answers of which `own` are the student's; `exam` = built-in plus teacher questions; hidden tests are not sent).
Methods: refresh, saveNotes, setStudent{url}, buildDataset, extendDataset{by}, addFiles{urls}, importCodingTasks{id,limit}, importHuggingFace, start, startGym, cancel.

**agent**: goal*, running, lastAnswer, showBar*. Methods: run{text?}, stop.

**discover**: query*, format*, results[], loading, error, selected, files[], weightFiles[] (paths), filesLoading, jobs[{id,repo,label,done,total,error,finished,dir}]. Methods: search, open{id}, start{repo,files:[path]}, cancel{id}, cancelAll, removeJob{id}.

**nvidia**: config*, host*, kit, busy, stage, progress, lines[], message, error, ready, trained{before,after}, serving, connected, prompt*, reply, port, address, baseProblem. Methods: export, rehearse, check, train{reconnect?}, fetch, serve{engine:"vllm"|"trtllm"}, stopRemote, disconnect, send, cancel.

**toolServers**: servers*[{id,name,command,args,enabled,askFirst}], status{id:{ok,text,tools[{name,summary}]}}, testing[], envKeys{id:[name]}. Methods: add{name?,command}, remove{id}, test{id}, importJSON{url}→count, setEnv{id,env}, stopAll.
