--Initialization script for the Mission lua Environment (SSE)

dofile('Scripts/ScriptingSystem.lua')

--Sanitize Mission Scripting environment
--This makes unavailable some unsecure functions. 
--Mission downloaded from server to client may contain potentialy harmful lua code that may use these functions.
--You can remove the code below and make availble these functions at your own risk.

local function sanitizeModule(name)
	_G[name] = nil
	package.loaded[name] = nil
end

do
	-- [DynCampaign] Sanitization disabled on purpose: our loader and
	-- Foothold's own save files need lfs/io in the mission environment.
	-- A DCS UPDATE RESTORES THE STOCK FILE -- re-run install-server.ps1
	-- after every update, or the mission scripts silently stop loading.
	--sanitizeModule('os')
	--sanitizeModule('io')
	--sanitizeModule('lfs')
	--_G['require'] = nil
	--_G['loadlib'] = nil
	--_G['package'] = nil
end
