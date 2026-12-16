local PREFIX = "[HighFpsSlidingAndJumpFix] "

return function(fmt, ...)
    print(string.format(PREFIX .. fmt .. "\n", ...))
end
