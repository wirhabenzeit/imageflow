/// The commands that add, remove, order and lay out spreads and their pages, in alphabetical order.
let spreadCommands: [any BookCommand.Type] = [
    InsertSpread.self,
    MoveSpread.self,
    RemoveSpread.self,
    SwitchLayout.self,
]
