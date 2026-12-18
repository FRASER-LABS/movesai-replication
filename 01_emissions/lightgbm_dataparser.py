# Copied from the MOVESAI model repository: lightGBM_demo/lightgbm_dataparser.py
# at commit d2b849c (emissions files unchanged since 2229689). Only paths, imports and
# comments were edited for this folder; see PROVENANCE.csv and 01_emissions/tests/.
import pandas as pd
import numpy as np
from typing import List, Tuple, Optional

class LightGBMDataParser:
    def __init__(self, csv_file: str = '../../data/mini1.csv', 
                 categorical_input_columns: Optional[List[str]] = ['geoid','year', 'sourcetype','fueltype','regclass', 'roadtype'],
                 continuous_input_columns: Optional[List[str]] = ['vmt', 'vehicles'],
                 na_filter: Optional[str]='drop',
                 rows_to_remove: Optional[List[str]] = ['pollutant', 'by'],
                 swap_fueltype: Optional[bool] = True):
                 
        """
        Initialize the LightGBMDataParser with a CSV file and optional categorical columns.
        
        Args:
            csv_file (str): Path to the CSV file
            categorical_input_columns (List[str], optional): List of column names to be treated as categorical
            continuous_input_columns (List[str], optional): List of column names to be treated as continuous
        """

        # Load the data
        self.df = pd.read_csv(csv_file)
        
        # Remove specified rows
        self.df = self.df[~self.df.index.isin(rows_to_remove)]

        if swap_fueltype:
            # Create a mask for rows where fueltype > 9
            mask = self.df['fueltype'].astype(float) > 9
            
            # Store the values temporarily
            temp_fueltype = self.df.loc[mask, 'fueltype'].copy()
            temp_regclass = self.df.loc[mask, 'regclass'].copy()
            
            # Swap the values
            self.df.loc[mask, 'fueltype'] = temp_regclass
            self.df.loc[mask, 'regclass'] = temp_fueltype

        # Filter out rows with missing values
        if na_filter == 'drop':
            self.df = self.df.dropna()
        elif na_filter == 'fill':
            self.df = self.df.fillna(0)
        elif na_filter == 'mean': # TODO: implement mean by group
            self.df = self.df.fillna(self.df.mean())

        # Store columns
        self.column_names = self.df.columns.tolist()
        self.categorical_input_columns = categorical_input_columns if categorical_input_columns is not None else []
        self.continuous_input_columns = continuous_input_columns if continuous_input_columns is not None else []
        self.input_columns = self.categorical_input_columns + self.continuous_input_columns
        self.potential_target_columns = [col for col in self.df.columns if col.startswith('emissions')]
        
        # Convert specified columns to categorical
        for col in self.categorical_input_columns:
            if col in self.df.columns:
                self.df[col] = self.df[col].astype('category')
    
    def split_data(self, 
                   split_ratio: float = 0.8, 
                   random_seed: Optional[int] = None, 
                   target_columns_subset: Optional[List[str]] = None,
                   filter: Optional[lambda x: bool] = None,
                   drop_columns: Optional[List[str]] = None) -> Tuple[pd.DataFrame, pd.DataFrame]:
        """
        Split the data into training and validation sets.
        
        Args:
            split_ratio (float): Ratio of training data (default: 0.8)
            random_seed (int, optional): Random seed for reproducibility
            target_columns_subset (List[str], optional): List of target columns to use
        Returns:
            Tuple[pd.DataFrame, pd.DataFrame]: Training and validation dataframes
        """

        if filter is not None:
            self.df = self.df[filter(self.df)]

        if drop_columns is not None:
            self.df = self.df.drop(columns=drop_columns)

        if random_seed is not None:
            np.random.seed(random_seed)
            
        # Shuffle the data
        df_shuffled = self.df.sample(frac=1)
        
        # Calculate split index
        split_idx = int(len(df_shuffled) * split_ratio)
        
        # Split the data
        train_df = df_shuffled[:split_idx]
        val_df = df_shuffled[split_idx:]

        if target_columns_subset is not None:
            tc = target_columns_subset
        else:
            tc = self.target_columns

        # Drop columns that are not in categorical_input_columns or continuous_input_columns
        columns_to_drop_for_input = [col for col in self.df.columns if col not in self.input_columns]
            
        # Drop the columns that are not in categorical_input_columns or continuous_input_columns
        X_train = train_df.drop(columns=columns_to_drop_for_input)
        X_val = val_df.drop(columns=columns_to_drop_for_input)

        # Create the target columns
        y_train = train_df[tc]
        y_val = val_df[tc]

        return X_train, y_train, X_val, y_val

    def get_categorical_columns(self) -> List[str]:
        """
        Get the list of categorical feature columns.
        
        Returns:
            List[str]: List of categorical feature column names
        """
        return self.categorical_input_columns

    def get_target_columns(self) -> List[str]:
        """
        Get the list of target column names.
        
        Returns:
            List[str]: List of target column names
        """
        return self.target_columns
