local Storage = include("glink/storage.lua")
local Launcher = {}
local jobs, errors, labels = {}, {}, {
    bridge = "GLink Bridge", hosting = "Hosting Manager"
}

local function report()
    local state = Storage.read("launcher/state")
    if type(state) == "table" and state.securityPolicy==1 and type(state.lease) == "string" and #state.lease == 64 and
        type(state.time) == "number" and math.abs(os.time() - state.time) <= 4 then return state end
end

function Launcher.Ensure(action, ready, complete)
    if ready() then if complete then complete(true) end; return end
    local job = jobs[action]
    if not job then
        errors[action] = nil
        job = {ready = ready, started = SysTime(), callbacks = {}}
        jobs[action] = job
    end
    if complete then table.insert(job.callbacks, complete) end
end

function Launcher.Status(action)
    local job = jobs[action]
    if job then return job.message or ("Starting " .. labels[action] .. "…") end
    local state = report()
    return errors[action] or state and state.status and state.status[action] or
        (state and labels[action] .. " is offline." or "Open GLink.exe and select Start Companion.")
end

local nextRead = 0
hook.Add("Think", "GLink.LocalLauncher", function()
    if not next(jobs) or SysTime() < nextRead then return end
    local now = SysTime()
    nextRead = now + .25
    local state = report()
    for _, action in ipairs({"bridge", "hosting"}) do
        local job = jobs[action]
        if job then
            local ready = job.ready()
            local problem
            if now - job.started > 15 then
                problem = not state and "Open GLink.exe and select Start Companion." or
                    (labels[action] .. " did not become ready. " .. (state.status and state.status[action] or ""))
            elseif job.sent and state and state.lease == job.lease and os.time() > job.sent + 2 then
                local message = state.status and state.status[action]
                if type(message) == "string" and (message:find(" exited ", 1, true) or message:find("Could not start", 1, true)) then
                    problem = message
                end
            end
            if ready or problem then
                jobs[action] = nil
                errors[action] = problem
                for _, complete in ipairs(job.callbacks) do complete(not not ready, problem) end
            elseif state and (state.lease ~= job.lease or job.sent and os.time() - job.sent >= 3) then
                local id = util.SHA256("launcher|" .. state.lease .. "|" .. action .. "|" .. now .. "|" .. math.random())
                if Storage.write("launcher/request-" .. action, {action = action, id = id, lease = state.lease}) then
                    job.lease, job.sent = state.lease, os.time()
                    job.message = "Checking " .. labels[action] .. " readiness…"
                end
            end
        end
    end
end)

return Launcher
