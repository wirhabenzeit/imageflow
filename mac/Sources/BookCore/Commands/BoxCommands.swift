/// The commands that change what boxes and photo sets hold, in alphabetical order.
let boxCommands: [any BookCommand.Type] = [
    AddSetItems.self,
    AssignSource.self,
    ClearBox.self,
    DragContent.self,
    MoveSetItem.self,
    RemoveSetItem.self,
    SetCrop.self,
    SwapContent.self,
]
