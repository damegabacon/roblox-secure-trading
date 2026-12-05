-- RunUnitTest: discovers and runs unit test cases under ServerStorage.UnitTest.Cases.
-- Each case module returns: function(t) ... end, using t.test(name, fn) and t.expect.
-- Usage (server, during Play): require(ServerStorage.UnitTest.RunUnitTest)(filter, timeout)
--   filter   optional string; runs only case modules whose name contains it
--   timeout  optional seconds per case (default 5)
local ServerStorage = game:GetService("ServerStorage")

local function fmt(v)
	if type(v) == "string" then
		return string.format("%q", v)
	end
	return tostring(v)
end

local expect = {}
function expect.equal(actual, expected)
	if actual ~= expected then
		error(string.format("expected %s, got %s", fmt(expected), fmt(actual)), 2)
	end
end
function expect.truthy(value)
	if not value then
		error(string.format("expected truthy, got %s", fmt(value)), 2)
	end
end
function expect.falsy(value)
	if value then
		error(string.format("expected falsy, got %s", fmt(value)), 2)
	end
end
function expect.near(actual, expected, tolerance)
	tolerance = tolerance or 1e-6
	if type(actual) ~= "number" or math.abs(actual - expected) > tolerance then
		error(string.format("expected %s within %s of %s", fmt(actual), fmt(tolerance), fmt(expected)), 2)
	end
end
function expect.throws(fn)
	local ok, err = pcall(fn)
	if ok then
		error("expected the function to throw, but it returned normally", 2)
	end
	return err
end
function expect.deepEqual(actual, expected)
	local function eq(a, b)
		if a == b then
			return true
		end
		if type(a) ~= "table" or type(b) ~= "table" then
			return false
		end
		for k, v in pairs(a) do
			if not eq(v, b[k]) then
				return false
			end
		end
		for k in pairs(b) do
			if a[k] == nil then
				return false
			end
		end
		return true
	end
	if not eq(actual, expected) then
		error("tables are not deeply equal", 2)
	end
end

-- Runs one test with a yield-based timeout (a case that never yields can't be preempted).
local function runOne(fn, timeout)
	local done, ok, err = false, false, nil
	local cpuStart = os.clock()
	task.spawn(function()
		ok, err = pcall(fn)
		done = true
	end)
	local waited = 0
	while not done and waited < timeout do
		waited += task.wait()
	end
	local elapsed = waited > 0 and waited or (os.clock() - cpuStart)
	if not done then
		return "timeout", elapsed, string.format("exceeded %.1fs", timeout)
	elseif ok then
		return "pass", elapsed, nil
	else
		return "fail", elapsed, tostring(err)
	end
end

return function(filter, timeout)
	timeout = timeout or 5
	local totals = { run = 0, passed = 0, failed = 0, failures = {} }
	local sessionStart = os.clock()

	for _, module in ipairs(ServerStorage.UnitTest.Cases:GetDescendants()) do
		if module:IsA("ModuleScript") and (filter == nil or string.find(module.Name, filter, 1, true)) then
			local okRequire, caseFn = pcall(require, module)
			if not okRequire or type(caseFn) ~= "function" then
				totals.run += 1
				totals.failed += 1
				local msg = string.format("%s | case did not return a function: %s", module.Name, tostring(caseFn))
				table.insert(totals.failures, msg)
				warn("[FAIL] " .. msg)
			else
				local t = { expect = expect }
				function t.test(name, fn)
					totals.run += 1
					local status, elapsed, message = runOne(fn, timeout)
					if status == "pass" then
						totals.passed += 1
						print(string.format("[PASS] %s > %s (%.3fs)", module.Name, name, elapsed))
					else
						totals.failed += 1
						local msg = string.format("%s > %s | %s", module.Name, name, message)
						table.insert(totals.failures, msg)
						warn(string.format("[%s] %s", string.upper(status), msg))
					end
				end
				local okRun, runErr = pcall(caseFn, t)
				if not okRun then
					totals.run += 1
					totals.failed += 1
					local msg = string.format("%s | error while building cases: %s", module.Name, tostring(runErr))
					table.insert(totals.failures, msg)
					warn("[FAIL] " .. msg)
				end
			end
		end
	end

	print(string.format("[SUMMARY] %d run, %d passed, %d failed, %.3fs", totals.run, totals.passed, totals.failed, os.clock() - sessionStart))
	return totals
end
