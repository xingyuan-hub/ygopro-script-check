-- Behaviour cases for the sample card 99900001.
--
-- Each entry is { name = "...", run = function(ctx) ... end }.  `ctx` gives you
-- ctx.effects (the effects initial_effect registered), ctx.makeCard{...},
-- ctx.makeGroup{...}, and the assert helpers.  The file shares one global env
-- with the card script, so TYPE_* / LOCATION_* / EFFECT_* are in scope.

return {
    {
        name = "target is available on an empty field",
        run = function(ctx)
            local e = ctx.effects[1]
            ctx.assertTrue(type(e.target) == "function", "effect has no target")
            -- chk=0 asks "can this effect be activated right now".
            ctx.assertTrue(e.target(e, 0, ctx.makeGroup({}), 1, 0, e, 0, 0, 0),
                "must pass: no monsters on the field, card can be summoned")
        end,
    },
    {
        name = "operation special summons the handler",
        run = function(ctx)
            local e = ctx.effects[1]
            local summoned = 0
            local old = Duel.SpecialSummon
            Duel.SpecialSummon = function(g, st) summoned = summoned + 1; return 1 end
            local ok, err = pcall(e.operation, e, 0, ctx.makeGroup({}), 1, 0, e, 0, 0)
            Duel.SpecialSummon = old
            if not ok then error(err, 0) end
            ctx.assertEqual(summoned, 1, "operation should special summon once")
        end,
    },
}
