/// The commands that set values of the book: its title, format, import mode and parameters, in alphabetical order.
let valueCommands: [any BookCommand.Type] = [
    InsertListItem.self,
    MoveListItem.self,
    RemoveListItem.self,
    ResetParameter.self,
    SelectFormat.self,
    SetImportMode.self,
    SetParameter.self,
    SetTitle.self,
    UpdateListItem.self,
]
