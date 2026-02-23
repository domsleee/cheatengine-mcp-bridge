-- No-input probe: record 500 frames with no input, playback, analyze drift at offsets 0/-1/+1
if _G.__tasProbe and _G.__tasProbe.timer then
  pcall(function() _G.__tasProbe.timer.Enabled = false end)
  pcall(function() _G.__tasProbe.timer.destroy() end)
end

local j = {
  done = false, ok = false, state = "wait_rec", msg = "wait_rec",
  target = 500, eps = 1e-6,
}
_G.__tasProbe = j

j.tasState = getAddressSafe("tasState")
j.tasCoords = getAddressSafe("tasCoords")
j.tasPlayCoords = getAddressSafe("tasPlayCoords")
j.replayCapture = getAddressSafe("replayCapture")
j.postMsg = readInteger(j.tasState + 0x14)
j.hwnd = readInteger(j.tasState + 0x10)

local function endErr(m)
  j.done=true; j.ok=false; j.msg="ERR "..tostring(m)
  if j.timer then pcall(function() j.timer.Enabled=false end); pcall(function() j.timer.destroy() end) end
end
local function endOk(m)
  j.done=true; j.ok=true; j.msg=m
  if j.timer then pcall(function() j.timer.Enabled=false end); pcall(function() j.timer.destroy() end) end
end
local function readCoord(base,idx)
  local o=base+idx*12; return readFloat(o) or 0,readFloat(o+4) or 0,readFloat(o+8) or 0
end
local function dist(ax,ay,az,bx,by,bz)
  local dx,dy,dz=ax-bx,ay-by,az-bz; return math.sqrt(dx*dx+dy*dy+dz*dz)
end
local function getReplayPtr() local p=readInteger(j.replayCapture); if not p or p==0 then return 0 end; return p end
local function getReplayFrame() local rp=getReplayPtr(); if rp==0 then return 0 end; return readInteger(rp+0x14) or 0 end
local function releaseAllKeys()
  local function send(msg,vk,lp) executeCodeEx(0,nil,j.postMsg,j.hwnd,msg,vk,lp) end
  send(0x101,0x25,0xC14B0001); send(0x101,0x27,0xC14D0001)
  send(0x101,0x26,0xC1480001); send(0x101,0x28,0xC1500001)
  send(0x101,0xA2,0xC01D0001); send(0x101,0x11,0xC01D0001)
  send(0x101,0x10,0xC02A0001); send(0x101,0xA0,0xC02A0001)
end
local function sendF5()
  executeCodeEx(0,nil,j.postMsg,j.hwnd,0x100,0x74,0x003F0001)
  -- no sleep here, timer-based
end

-- Restart detection
j.oldReplayPtr = getReplayPtr()
j.oldFrame = getReplayFrame()
j.sawCandidate = false
j.candidateFrame = 0
j.candidateTime = 0
j.restartTick = getTickCount()

local function beginRestart(ns)
  j.oldReplayPtr=getReplayPtr(); j.oldFrame=getReplayFrame()
  j.sawCandidate=false; j.candidateFrame=0; j.candidateTime=0
  j.restartTick=getTickCount(); j.state=ns
end
local function tickRestart(nextFn)
  local now=getTickCount(); local elapsed=now-j.restartTick
  local rp=getReplayPtr(); local frame=getReplayFrame()
  local early=frame>=0 and frame<120; local ptrSeen=rp~=0
  local settled=elapsed>=900 and early and ptrSeen
  local forced=elapsed>=2200 and (early or ptrSeen)
  local frameReset=j.oldFrame>0 and frame+40<j.oldFrame
  local hit=frameReset or settled or forced
  if hit and not j.sawCandidate then j.sawCandidate=true; j.candidateFrame=frame; j.candidateTime=now; return end
  if j.sawCandidate then
    if frame>j.candidateFrame or (now-j.candidateTime)>=150 then nextFn(frame); return end
  end
  if elapsed>8000 then endErr("restart timeout "..j.state) end
end

j.timer=createTimer(nil); j.timer.Interval=10
j.timer.OnTimer=function()
  local ok2,err2=pcall(function()
    if j.done then return end

    if j.state=="wait_rec" then
      tickRestart(function()
        writeInteger(j.tasState+0x00,1); j.recTick=getTickCount()
        j.state="recording"; j.msg="recording"
      end); return
    end

    if j.state=="recording" then
      local count=readInteger(j.tasState+0x08) or 0
      j.msg="recording c="..count
      if count>=j.target then
        releaseAllKeys(); writeInteger(j.tasState+0x00,0)
        writeInteger(j.tasState+0x18,0); writeInteger(j.tasState+0x34,-1)
        j.recordedCount=readInteger(j.tasState+0x08) or 0
        writeInteger(j.tasState+0x0C,0); writeInteger(j.tasState+0x18,0)
        writeInteger(j.tasState+0x30,2); writeInteger(j.tasState+0x34,-1)
        writeInteger(j.tasState+0x38,-1); writeInteger(j.tasState+0x3C,-1)
        writeInteger(j.tasState+0x40,-1); writeInteger(j.tasState+0x44,-1)
        releaseAllKeys()
        -- Send F5 to restart for playback
        executeCodeEx(0,nil,j.postMsg,j.hwnd,0x100,0x74,0x003F0001)
        beginRestart("wait_f5up"); j.f5Tick=getTickCount(); j.msg="wait f5up"; return
      end
      if getTickCount()-j.recTick>30000 then endErr("rec timeout c="..count) end; return
    end

    if j.state=="wait_f5up" then
      if getTickCount()-j.f5Tick>=80 then
        executeCodeEx(0,nil,j.postMsg,j.hwnd,0x101,0x74,0xC03F0001)
        j.state="wait_play"; j.msg="wait play"
        beginRestart("wait_play")
      end
      return
    end

    if j.state=="wait_play" then
      tickRestart(function()
        writeInteger(j.tasState+0x34,-1)
        writeInteger(j.tasState+0x00,2); j.playTick=getTickCount()
        j.state="playing"; j.msg="playing"
      end); return
    end

    if j.state=="playing" then
      local mode=readInteger(j.tasState+0x00) or 0
      local idx=readInteger(j.tasState+0x0C) or 0
      j.msg="playing idx="..idx
      if mode==0 then j.state="analyze"; j.msg="analyze"; return end
      if getTickCount()-j.playTick>30000 then endErr("play timeout") end; return
    end

    if j.state=="analyze" then
      local count=readInteger(j.tasState+0x08) or j.recordedCount or 0
      local first0,max0=-1,0; local firstM1,maxM1=-1,0; local firstP1,maxP1=-1,0
      for i=0,count-1 do
        local rx,ry,rz=readCoord(j.tasCoords,i)
        local px,py,pz=readCoord(j.tasPlayCoords,i)
        local d0=dist(px,py,pz,rx,ry,rz)
        if d0>max0 then max0=d0 end
        if first0<0 and d0>j.eps then first0=i end
        if i>=1 then
          local rx2,ry2,rz2=readCoord(j.tasCoords,i-1)
          local dM1=dist(px,py,pz,rx2,ry2,rz2)
          if dM1>maxM1 then maxM1=dM1 end
          if firstM1<0 and dM1>j.eps then firstM1=i end
        end
        if i<count-1 then
          local rx3,ry3,rz3=readCoord(j.tasCoords,i+1)
          local dP1=dist(px,py,pz,rx3,ry3,rz3)
          if dP1>maxP1 then maxP1=dP1 end
          if firstP1<0 and dP1>j.eps then firstP1=i end
        end
      end
      endOk(string.format(
        "c=%d off0:f=%d,m=%.9f off-1:f=%d,m=%.9f off+1:f=%d,m=%.9f",
        count,first0,max0,firstM1,maxM1,firstP1,maxP1
      ))
      return
    end
  end)
  if not ok2 then endErr(err2) end
end

return "PROBE STARTED"
